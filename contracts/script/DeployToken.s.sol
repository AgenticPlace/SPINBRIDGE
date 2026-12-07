// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {ICreate3d} from "../src/interfaces/ICreate3d.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Create3dFactory} from "../src/token/SpinXERC20Create3dFactory.sol";
import {MockCanonical, MockWar} from "../test/mocks/MockTokens.sol";

interface IBridgeWiring {
    function owner() external view returns (address);
    function peers(uint256 chainId) external view returns (address);
    function routes(address localToken, uint256 remoteChainId) external view returns (address);
    function lockboxOf(address xToken) external view returns (address);
    function setRoute(address localToken, uint256 remoteChainId, address remoteToken) external;
    function setLockbox(address xToken, address lockbox) external;
}

/// @title DeployToken — deploy one SPINBRIDGE token family on one chain, through Create3d.
/// @author Professor Codephreak
/// @notice Run it once per chain with the SAME broadcaster key, SALT_TAG, TOKEN_SYMBOL and TOKEN_DECIMALS and
///         the token lands at the same address on every chain. Nothing else is part of the address: the
///         name, the owner, the limits, the bridge and the compiler build can all differ.
///
///             FOUNDRY_PROFILE=create3d forge script script/DeployToken.s.sol --rpc-url <rpc> --broadcast ...
///
///         The profile matters: the canonical Create3d uses PUSH0, so the default (london) profile cannot
///         simulate a call to it.
///
///         What it does, in order, skipping whatever is already there:
///           1. Create3d: must be at CREATE3D with the canonical runtime code hash. On a local chain
///              (31337, 31338) it is placed from the published artifact; on any other chain its absence
///              stops the script. Placing the factory on a live chain is a decision, not a side effect.
///           2. The token factory, through Create3d from the broadcaster.
///           3. The token, with BRIDGE's limits seeded in the same transaction, owned by OWNER.
///           4. On the canonical chain: the lockbox (the token owner's call).
///           5. On BRIDGE, if the broadcaster owns it: the routes to PEER_CHAIN_IDS and the lockbox.
///         Whatever the broadcaster may not do is printed as a to-do for the owner. Then
///         deployments/<chainId>.<symbol>.json is written.
///
///         env:
///           SALT_TAG        string   salt namespace                              (default "spinbridge.v1")
///           OWNER           address  token owner                                 (default: broadcaster)
///           TOKEN_NAME / TOKEN_SYMBOL / TOKEN_DECIMALS                          (required)
///           BRIDGE          address  the SpinBridge that gets limits and routes  (default: none)
///           MINT_LIMIT / BURN_LIMIT  BRIDGE's per-day limits, token base units   (required with BRIDGE)
///           PEER_CHAIN_IDS  1,2,3    chains to route this token to               (default none)
///           CANONICAL       none | 0x… | deploy-mock | deploy-mock-war           (default none)
///           MOCK_HOLDER     address  who receives a mock canonical's supply      (default: broadcaster)
///           TOKEN_SALT      bytes32  the token's salt, e.g. one mined for a vanity address by
///                                    deploy/token-vanity.mjs               (default: keccak256(SALT_TAG ++ ".token"))
///           CREATE3D        address  the Create3d factory on this chain          (default: canonical)
contract DeployToken is Script {
    address internal constant CREATE3D_CANONICAL = 0xa5A2581d564248801cc5e06DbB764c99c170320A;
    bytes32 internal constant CREATE3D_FACTORY_SALT = keccak256("deltaverse.create3d.v1");
    bytes32 internal constant CREATE3D_RUNTIME_HASH =
        0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7;
    string internal constant CREATE3D_ARTIFACT = "artifacts/create3d/Create3d.json";

    // Script state lives in storage to keep every function stack-shallow.
    string internal saltTag;
    address internal broadcaster;
    address internal owner;
    string internal tokenName;
    string internal tokenSymbol;
    uint8 internal tokenDecimals;
    address internal bridgeAddr;
    uint256 internal mintLimit;
    uint256 internal burnLimit;
    uint256[] internal peerChainIds;
    string internal canonicalCfg;
    address internal mockHolder;
    bytes32 internal tokenSalt;

    ICreate3d internal c3;
    SpinXERC20Create3dFactory internal factory;
    SpinXERC20 internal token;
    address internal canonical;
    address internal lockbox;
    bool internal tokenIsNew;

    function run() external {
        _readEnv();
        console2.log("chainId", block.chainid);
        console2.log("broadcaster", broadcaster);
        console2.log("owner", owner);

        vm.startBroadcast();
        _create3d();
        _deployFactory();
        _deployToken();
        _deployCanonicalAndLockbox();
        _wire();
        vm.stopBroadcast();
        _record();
    }

    /// @dev An owner with no code is a wallet. A wallet owner must be named on purpose (OWNER_IS_EOA=1), so a
    ///      mistyped multisig address, or a multisig that does not exist on this chain, cannot become the owner.
    function _checkOwner() internal view {
        if (owner != broadcaster && owner.code.length == 0) {
            require(
                vm.envOr("OWNER_IS_EOA", false),
                "OWNER has no code on this chain: set OWNER_IS_EOA=1 if a wallet owner is meant"
            );
        }
    }

    function _readEnv() internal {
        (, address b,) = vm.readCallers();
        broadcaster = b;
        saltTag = vm.envOr("SALT_TAG", string("spinbridge.v1"));
        owner = vm.envOr("OWNER", b);
        _checkOwner();
        tokenName = vm.envString("TOKEN_NAME");
        tokenSymbol = vm.envString("TOKEN_SYMBOL");
        uint256 dec = vm.envUint("TOKEN_DECIMALS");
        require(dec <= type(uint8).max, "TOKEN_DECIMALS does not fit uint8");
        tokenDecimals = uint8(dec);
        bridgeAddr = vm.envOr("BRIDGE", address(0));
        if (bridgeAddr != address(0)) {
            mintLimit = vm.envUint("MINT_LIMIT");
            burnLimit = vm.envUint("BURN_LIMIT");
        }
        peerChainIds = vm.envOr("PEER_CHAIN_IDS", ",", new uint256[](0));
        canonicalCfg = vm.envOr("CANONICAL", string("none"));
        mockHolder = vm.envOr("MOCK_HOLDER", b);
        tokenSalt = vm.envOr("TOKEN_SALT", _salt(".token"));
        c3 = ICreate3d(vm.envOr("CREATE3D", CREATE3D_CANONICAL));
    }

    function _salt(string memory suffix) internal view returns (bytes32) {
        return keccak256(abi.encodePacked(saltTag, suffix));
    }

    function _local() internal view returns (bool) {
        return block.chainid == 31337 || block.chainid == 31338;
    }

    function _create3d() internal {
        if (address(c3).code.length != 0) {
            require(
                address(c3).codehash == CREATE3D_RUNTIME_HASH,
                "code at CREATE3D is not the canonical Create3d"
            );
            console2.log("create3d (live)", address(c3));
            return;
        }
        require(
            _local() && address(c3) == CREATE3D_CANONICAL,
            "Create3d is absent on this chain: place it deliberately first, a token deploy never does"
        );
        require(CREATE2_FACTORY.code.length != 0, "no CREATE2 deployer (0x4e59...956C) on this chain");
        bytes memory init = vm.parseJsonBytes(vm.readFile(CREATE3D_ARTIFACT), ".bytecode");
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(CREATE3D_FACTORY_SALT, init));
        require(ok && address(c3).codehash == CREATE3D_RUNTIME_HASH, "local Create3d bootstrap failed");
        console2.log("create3d (placed, local chain)", address(c3));
    }

    function _deployFactory() internal {
        bytes32 s = _salt(".create3d-factory");
        address p = c3.addressOf(broadcaster, s);
        if (p.code.length == 0) {
            address d = c3.deploy(
                s, abi.encodePacked(type(SpinXERC20Create3dFactory).creationCode, abi.encode(address(c3)))
            );
            require(d == p, "factory address drift");
            console2.log("factory (deployed)", p);
        } else {
            console2.log("factory (live)", p);
        }
        factory = SpinXERC20Create3dFactory(p);
        require(address(factory.CREATE3D()) == address(c3), "code at the factory address is not this factory");
    }

    function _deployToken() internal {
        address p = factory.computeXERC20Address(broadcaster, tokenSymbol, tokenDecimals, tokenSalt);
        token = SpinXERC20(p);
        if (p.code.length != 0) {
            // Create3d does not check what sits at an address: read it back before trusting it.
            require(token.FACTORY() == address(factory), "token address holds a contract of another factory");
            require(
                _eq(token.symbol(), tokenSymbol) && token.decimals() == tokenDecimals,
                "token address holds a different token"
            );
            console2.log("token (live)", p);
            return;
        }
        address[] memory bridges = new address[](bridgeAddr == address(0) ? 0 : 1);
        uint256[] memory mints = new uint256[](bridges.length);
        uint256[] memory burns = new uint256[](bridges.length);
        if (bridges.length == 1) (bridges[0], mints[0], burns[0]) = (bridgeAddr, mintLimit, burnLimit);
        address d = factory.deployXERC20(
            tokenName, tokenSymbol, tokenDecimals, tokenSalt, owner, bridges, mints, burns
        );
        require(d == p, "token address drift");
        tokenIsNew = true;
        console2.log("token (deployed)", p);
    }

    function _mock(string memory suffix, bytes memory creationCode) internal returns (address at) {
        at = c3.addressOf(broadcaster, _salt(suffix));
        if (at.code.length == 0) require(c3.deploy(_salt(suffix), creationCode) == at, "mock address drift");
    }

    function _deployCanonicalAndLockbox() internal {
        if (_eq(canonicalCfg, "deploy-mock")) {
            canonical = _mock(
                ".mock-canonical", abi.encodePacked(type(MockCanonical).creationCode, abi.encode(mockHolder))
            );
            console2.log("mock canonical (18 dec)", canonical);
        } else if (_eq(canonicalCfg, "deploy-mock-war")) {
            canonical =
                _mock(".mock-war", abi.encodePacked(type(MockWar).creationCode, abi.encode(mockHolder)));
            console2.log("mock wAR (12 dec)", canonical);
        } else if (!_eq(canonicalCfg, "none")) {
            canonical = vm.parseAddress(canonicalCfg);
            require(canonical.code.length > 0, "CANONICAL has no code on this chain");
            console2.log("canonical", canonical);
        }
        if (canonical == address(0)) return;

        address pl = factory.computeLockboxAddress(address(token), canonical, _salt(".lockbox"));
        if (pl.code.length > 0) {
            require(token.lockbox() == pl, "lockbox address holds code the token does not use");
            lockbox = pl;
            console2.log("lockbox (live)", lockbox);
        } else if (token.owner() == broadcaster) {
            lockbox = factory.deployLockbox(address(token), canonical, _salt(".lockbox"));
            require(lockbox == pl, "lockbox address drift");
            console2.log("lockbox (deployed)", lockbox);
        } else {
            console2.log("TODO token owner: factory.deployLockbox(token, canonical, salt('.lockbox')) ->", pl);
        }
    }

    function _wire() internal {
        if (bridgeAddr == address(0)) return;
        require(bridgeAddr.code.length != 0, "BRIDGE has no code on this chain");

        // Limits were seeded with the token. On a token that was already there, only its owner can set them.
        bool limitsOk = token.mintingMaxLimitOf(bridgeAddr) == mintLimit
            && token.burningMaxLimitOf(bridgeAddr) == burnLimit;
        if (!limitsOk && !tokenIsNew) {
            if (token.owner() == broadcaster) token.setLimits(bridgeAddr, mintLimit, burnLimit);
            else console2.log("TODO token owner: token.setLimits(BRIDGE, MINT_LIMIT, BURN_LIMIT)");
        }

        IBridgeWiring br = IBridgeWiring(bridgeAddr);
        if (br.owner() != broadcaster) {
            console2.log(
                "TODO bridge owner: setRoute(token, peer, token) per peer, and setLockbox(token, lockbox)"
            );
            return;
        }
        for (uint256 i = 0; i < peerChainIds.length; i++) {
            uint256 cid = peerChainIds[i];
            // the token is at this same address on every chain, so the remote token is this address
            if (br.routes(address(token), cid) != address(token)) {
                br.setRoute(address(token), cid, address(token));
            }
            if (br.peers(cid) == address(0)) console2.log("note: BRIDGE has no peer yet for chain", cid);
        }
        if (lockbox != address(0) && br.lockboxOf(address(token)) != lockbox) {
            br.setLockbox(address(token), lockbox);
        }
        console2.log("wired on the bridge: routes, lockbox");
    }

    function _record() internal {
        string memory j = "t";
        vm.serializeUint(j, "chainId", block.chainid);
        vm.serializeString(j, "saltTag", saltTag);
        vm.serializeBytes32(j, "tokenSalt", tokenSalt);
        vm.serializeAddress(j, "broadcaster", broadcaster);
        vm.serializeAddress(j, "owner", token.owner());
        vm.serializeAddress(j, "create3d", address(c3));
        vm.serializeAddress(j, "factory", address(factory));
        vm.serializeAddress(j, "token", address(token));
        vm.serializeString(j, "tokenName", token.name());
        vm.serializeString(j, "tokenSymbol", tokenSymbol);
        vm.serializeUint(j, "tokenDecimals", tokenDecimals);
        vm.serializeAddress(j, "canonical", canonical);
        vm.serializeAddress(j, "lockbox", lockbox);
        vm.serializeAddress(j, "bridge", bridgeAddr);
        vm.serializeUint(j, "peerChainIds", peerChainIds);
        vm.serializeUint(j, "mintLimit", mintLimit);
        string memory out = vm.serializeUint(j, "burnLimit", burnLimit);
        string memory path =
            string.concat("deployments/", vm.toString(block.chainid), ".", tokenSymbol, ".json");
        vm.writeJson(out, path);
        console2.log("wrote", path);
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
