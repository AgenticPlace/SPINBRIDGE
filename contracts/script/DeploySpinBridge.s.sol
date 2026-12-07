// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {SpinBridge} from "../src/SpinBridge.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {MockCanonical, MockWar} from "../test/mocks/MockTokens.sol";

/// @title DeploySpinBridge — the ONLY signing path for SPINBRIDGE (anvil today, the real rail later).
/// @notice Deterministic CREATE2 through the default deployer (Nick's factory, 0x4e59…956C — the same
///         address forge's `new C{salt: s}()` uses under `--broadcast`, and the one anvil pre-deploys).
///         Every address is PREDICTED first and the script reverts if a deployment lands elsewhere
///         (artifact/ctor drift guard, mirrors DeltaVerse `deploy-scientific-multichain.mjs`).
///         Idempotent: anything already live at its predicted address is skipped.
///
///         Same-address-everywhere requires the SAME broadcaster key, SALT_TAG, OWNER,
///         ATTESTERS and THRESHOLD on every chain — those are the only inputs to the initcode.
///
///         env:
///           SALT_TAG        string   namespace for all salts            (default "spinbridge.v1")
///           OWNER           address  bridge/token owner (Ownable2Step)   (default: broadcaster)
///           OWNER_IS_EOA    bool     required when OWNER is another address with no code here
///           ATTESTERS       a,b,c    attester addresses                  (required)
///           THRESHOLD       uint     M of N                              (required)
///           PEER_CHAIN_IDS  1,2,3    remote chain ids to wire            (default none)
///           TOKEN_NAME/TOKEN_SYMBOL/TOKEN_DECIMALS                          (default "SPIN xSCI"/"xSCI"/18)
///           MINT_LIMIT/BURN_LIMIT  per-day limits for THIS bridge         (default 1000e18)
///           CANONICAL       none | deploy-mock | deploy-mock-war | 0x…   canonical asset to lockbox on this chain (default none)
///                           deploy-mock = 18-dec fixed-supply (SCIEN·TIFIC shape); deploy-mock-war = 12-dec (wAR shape)
///           MOCK_HOLDER     address  who receives the mock's genesis supply (default: broadcaster)
///
///         Wiring (limits/peers/routes/lockbox) is only performed when OWNER == broadcaster; otherwise
///         it is printed as a to-do for the owner.
contract DeploySpinBridge is Script {
    // Script state lives in storage (scripts are contracts) to keep every function stack-shallow.
    string internal saltTag;
    address internal broadcaster;
    address internal owner;
    address[] internal attesters;
    uint256 internal threshold;
    uint256[] internal peerChainIds;
    string internal tokenName;
    string internal tokenSymbol;
    uint8 internal tokenDecimals;
    uint256 internal mintLimit;
    uint256 internal burnLimit;
    string internal canonicalCfg;
    address internal mockHolder;

    bytes32 internal factorySalt;
    bytes32 internal tokenSalt;
    bytes32 internal bridgeSalt;
    bytes32 internal canonSalt;
    bytes32 internal lockboxSalt;

    SpinXERC20Factory internal factory;
    SpinXERC20 internal token;
    SpinBridge internal bridge;
    address internal pBridge;
    address internal canonical;
    address internal lockbox;

    function run() external {
        _readEnv();
        require(CREATE2_FACTORY.code.length > 0, "no CREATE2 deployer (0x4e59...956C) on this chain");
        console2.log("chainId", block.chainid);
        console2.log("broadcaster", broadcaster);
        console2.log("owner", owner);

        vm.startBroadcast();
        _deployFactory();
        _deployToken();
        _deployBridge();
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
        attesters = vm.envAddress("ATTESTERS", ",");
        threshold = vm.envUint("THRESHOLD");
        peerChainIds = vm.envOr("PEER_CHAIN_IDS", ",", new uint256[](0));
        tokenName = vm.envOr("TOKEN_NAME", string("SPIN xSCI"));
        tokenSymbol = vm.envOr("TOKEN_SYMBOL", string("xSCI"));
        tokenDecimals = uint8(vm.envOr("TOKEN_DECIMALS", uint256(18)));
        mintLimit = vm.envOr("MINT_LIMIT", uint256(1000e18));
        burnLimit = vm.envOr("BURN_LIMIT", uint256(1000e18));
        canonicalCfg = vm.envOr("CANONICAL", string("none"));
        mockHolder = vm.envOr("MOCK_HOLDER", b);

        factorySalt = keccak256(abi.encodePacked(saltTag, ".factory"));
        tokenSalt = keccak256(abi.encodePacked(saltTag, ".token"));
        bridgeSalt = keccak256(abi.encodePacked(saltTag, ".bridge"));
        canonSalt = keccak256(abi.encodePacked(saltTag, ".mock-canonical"));
        lockboxSalt = keccak256(abi.encodePacked(saltTag, ".lockbox"));
    }

    function _deployFactory() internal {
        address p = computeCreate2Address(factorySalt, keccak256(type(SpinXERC20Factory).creationCode));
        if (p.code.length > 0) {
            factory = SpinXERC20Factory(p);
            console2.log("factory (live)", p);
        } else {
            factory = new SpinXERC20Factory{salt: factorySalt}();
            require(address(factory) == p, "factory address drift");
            console2.log("factory (deployed)", p);
        }
    }

    function _deployToken() internal {
        address p =
            factory.computeXERC20Address(broadcaster, tokenName, tokenSymbol, tokenDecimals, tokenSalt);
        if (p.code.length > 0) {
            token = SpinXERC20(p);
            console2.log("token (live)", p);
        } else {
            address[] memory none = new address[](0);
            uint256[] memory noneU = new uint256[](0);
            token = SpinXERC20(
                factory.deployXERC20(
                    tokenName, tokenSymbol, tokenDecimals, tokenSalt, owner, none, noneU, noneU
                )
            );
            require(address(token) == p, "token address drift");
            console2.log("token (deployed)", p);
        }
    }

    function _deployBridge() internal {
        bytes memory initCode =
            abi.encodePacked(type(SpinBridge).creationCode, abi.encode(owner, attesters, threshold));
        pBridge = computeCreate2Address(bridgeSalt, keccak256(initCode));
        if (pBridge.code.length > 0) {
            bridge = SpinBridge(pBridge);
            console2.log("bridge (live)", pBridge);
        } else {
            bridge = new SpinBridge{salt: bridgeSalt}(owner, attesters, threshold);
            require(address(bridge) == pBridge, "bridge address drift");
            console2.log("bridge (deployed)", pBridge);
        }
    }

    function _deployCanonicalAndLockbox() internal {
        if (_eq(canonicalCfg, "deploy-mock")) {
            address p = computeCreate2Address(
                canonSalt,
                keccak256(abi.encodePacked(type(MockCanonical).creationCode, abi.encode(mockHolder)))
            );
            if (p.code.length > 0) {
                canonical = p;
            } else {
                canonical = address(new MockCanonical{salt: canonSalt}(mockHolder));
                require(canonical == p, "mock canonical address drift");
            }
            console2.log("mock canonical (18 dec)", canonical);
        } else if (_eq(canonicalCfg, "deploy-mock-war")) {
            bytes32 warSalt = keccak256(abi.encodePacked(saltTag, ".mock-war"));
            address p = computeCreate2Address(
                warSalt, keccak256(abi.encodePacked(type(MockWar).creationCode, abi.encode(mockHolder)))
            );
            if (p.code.length > 0) {
                canonical = p;
            } else {
                canonical = address(new MockWar{salt: warSalt}(mockHolder));
                require(canonical == p, "mock wAR address drift");
            }
            require(tokenDecimals == 12, "TOKEN_DECIMALS must be 12 for the wAR-shaped canonical");
            console2.log("mock wAR (12 dec)", canonical);
        } else if (!_eq(canonicalCfg, "none")) {
            canonical = vm.parseAddress(canonicalCfg);
            require(canonical.code.length > 0, "CANONICAL has no code on this chain");
            console2.log("canonical", canonical);
        }
        if (canonical == address(0)) return;

        address pl = factory.computeLockboxAddress(address(token), canonical, lockboxSalt);
        if (pl.code.length > 0) {
            lockbox = pl;
            console2.log("lockbox (live)", lockbox);
        } else if (owner == broadcaster) {
            lockbox = factory.deployLockbox(address(token), canonical, lockboxSalt);
            require(lockbox == pl, "lockbox address drift");
            console2.log("lockbox (deployed)", lockbox);
        } else {
            console2.log("TODO owner: factory.deployLockbox(token, canonical, salt) ->", pl);
        }
    }

    function _wire() internal {
        if (owner != broadcaster) {
            console2.log(
                "OWNER != broadcaster: skipping wiring (setLimits/setPeer/setRoute/setLockbox are owner calls)"
            );
            return;
        }
        if (
            token.mintingMaxLimitOf(address(bridge)) != mintLimit
                || token.burningMaxLimitOf(address(bridge)) != burnLimit
        ) {
            token.setLimits(address(bridge), mintLimit, burnLimit);
        }
        for (uint256 i = 0; i < peerChainIds.length; i++) {
            uint256 cid = peerChainIds[i];
            // same address on every chain — the peer bridge and the peer token ARE our addresses
            if (bridge.peers(cid) != pBridge) bridge.setPeer(cid, pBridge);
            if (bridge.routes(address(token), cid) != address(token)) {
                bridge.setRoute(address(token), cid, address(token));
            }
        }
        if (lockbox != address(0) && bridge.lockboxOf(address(token)) != lockbox) {
            bridge.setLockbox(address(token), lockbox);
        }
        console2.log("wired: limits, peers, routes, lockbox");
    }

    function _record() internal {
        string memory j = "d";
        vm.serializeUint(j, "chainId", block.chainid);
        vm.serializeString(j, "saltTag", saltTag);
        vm.serializeAddress(j, "broadcaster", broadcaster);
        vm.serializeAddress(j, "owner", owner);
        vm.serializeAddress(j, "factory", address(factory));
        vm.serializeAddress(j, "token", address(token));
        vm.serializeString(j, "tokenSymbol", tokenSymbol);
        vm.serializeUint(j, "tokenDecimals", tokenDecimals);
        vm.serializeAddress(j, "bridge", address(bridge));
        vm.serializeAddress(j, "canonical", canonical);
        vm.serializeAddress(j, "lockbox", lockbox);
        vm.serializeAddress(j, "attesters", attesters);
        vm.serializeUint(j, "threshold", threshold);
        vm.serializeUint(j, "peerChainIds", peerChainIds);
        vm.serializeUint(j, "mintLimit", mintLimit);
        string memory out = vm.serializeUint(j, "burnLimit", burnLimit);
        string memory path = string.concat("deployments/", vm.toString(block.chainid), ".json");
        vm.writeJson(out, path);
        console2.log("wrote", path);
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
