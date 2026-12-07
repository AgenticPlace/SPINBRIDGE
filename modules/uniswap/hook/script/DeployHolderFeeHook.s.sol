// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

import {HolderFeeHook} from "../src/HolderFeeHook.sol";
import {IHolderFeeHook} from "../src/interfaces/IHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

/// @notice Deploys a HolderFeeHook from a settings file (config/<name>.json, written by hand or by ui/admin.html).
///
///   HOOK_CONFIG=config/example.json forge script script/DeployHolderFeeHook.s.sol --rpc-url <rpc> --sender <address>
///   add `--ledger` or `--account <keystore>` and `--broadcast` only when the owner decides to send.
///
///         No key is read from the environment. With "deployRouter": true a HolderSwapRouter is deployed first
///         and trusted beside any listed in "trustedRouters". The salt is mined so the address carries the
///         hook's flags (0x1080); every setting is part of the init code, so any change is a new address.
/// @author Professor Codephreak
contract DeployHolderFeeHook is Script {
    using stdJson for string;

    uint160 internal constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);
    uint256 internal constant MAX_LOOP = 500_000;

    function run() external returns (HolderFeeHook hook, address router) {
        string memory path = vm.envString("HOOK_CONFIG");
        string memory j = vm.readFile(path);
        IPoolManager manager = IPoolManager(j.readAddress(".poolManager"));
        require(address(manager).code.length > 0, "poolManager has no code on this chain");

        HolderFeeHook.Config memory cfg = _settings(j);
        if (j.readBool(".deployRouter")) {
            vm.broadcast();
            router = address(new HolderSwapRouter(manager));
            cfg.trustedRouters = _append(cfg.trustedRouters, router);
        }

        bytes32 initCodeHash = keccak256(abi.encodePacked(type(HolderFeeHook).creationCode, abi.encode(manager, cfg)));
        (address predicted, bytes32 salt) = mine(CREATE2_FACTORY, initCodeHash);
        vm.broadcast();
        hook = new HolderFeeHook{salt: salt}(manager, cfg);
        require(address(hook) == predicted, "hook address mismatch");

        console2.log("chainId          ", block.chainid);
        console2.log("PoolManager      ", address(manager));
        console2.log("HolderSwapRouter ", router);
        console2.log("HolderFeeHook    ", address(hook));
        console2.logBytes32(salt);
    }

    function _settings(string memory j) internal view returns (HolderFeeHook.Config memory cfg) {
        cfg.baseFee = uint24(j.readUint(".baseFee"));
        address[] memory tokens = j.readAddressArray(".holdingTokens");
        uint256[] memory mins = j.readUintArray(".holdingMins");
        uint256[] memory fees = j.readUintArray(".holdingFees");
        require(tokens.length == mins.length && tokens.length == fees.length, "holding arrays differ in length");
        cfg.holdings = new IHolderFeeHook.Holding[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) {
            require(tokens[i].code.length > 0, "a holding token has no code on this chain");
            require(fees[i] <= type(uint24).max, "fee does not fit uint24");
            cfg.holdings[i] = IHolderFeeHook.Holding(tokens[i], mins[i], uint24(fees[i]));
        }
        cfg.accountRegistry = j.readAddress(".accountRegistry");
        cfg.accountImplementation = j.readAddress(".accountImplementation");
        cfg.trustedRouters = j.readAddressArray(".trustedRouters");
    }

    function _append(address[] memory a, address x) internal pure returns (address[] memory b) {
        b = new address[](a.length + 1);
        for (uint256 i; i < a.length; ++i) {
            b[i] = a[i];
        }
        b[a.length] = x;
    }

    function mine(address deployer, bytes32 initCodeHash) public view returns (address, bytes32) {
        for (uint256 salt; salt < MAX_LOOP; ++salt) {
            address a =
                address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash)))));
            if (uint160(a) & Hooks.ALL_HOOK_MASK == FLAGS && a.code.length == 0) return (a, bytes32(salt));
        }
        revert("no salt found");
    }
}
