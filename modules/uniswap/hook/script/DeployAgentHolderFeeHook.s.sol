// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

import {AgentHolderFeeHook} from "../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

/// @notice Deploys HolderSwapRouter, mines a CREATE2 salt whose address carries the hook's permission flags,
///         and deploys AgentHolderFeeHook through the CREATE2 deployer proxy.
///
///   INFT=0x... [THOT=0x...] [ACCOUNT_REGISTRY=0x... ACCOUNT_IMPLEMENTATION=0x...] \
///   [BASE_FEE=1618] [HOLDER_FEE=618] \
///   forge script script/DeployAgentHolderFeeHook.s.sol --rpc-url <rpc> --account <keystore>      # dry run
///   (add --broadcast only when the operator decides to send)
///
/// @dev The salt search is v4-periphery's HookMiner (test/shared/HookMiner.sol:22-41 at c6e4754) with the
///      init-code hash computed once instead of per iteration. It is inlined so the project needs no
///      v4-periphery checkout, whose HookMiner path moved from src/utils/ to test/shared/.
contract DeployAgentHolderFeeHook is Script {
    uint160 internal constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);
    uint256 internal constant MAX_LOOP = 160_444;

    function run() external returns (HolderSwapRouter router, AgentHolderFeeHook hook) {
        IPoolManager manager = IPoolManager(poolManagerFor(block.chainid));

        vm.startBroadcast();
        router = new HolderSwapRouter(manager);
        vm.stopBroadcast();

        address[] memory routers = new address[](1);
        routers[0] = address(router);
        AgentHolderFeeHook.Config memory cfg = AgentHolderFeeHook.Config({
            baseFee: uint24(vm.envOr("BASE_FEE", uint256(1618))), // 0.1618%
            holderFee: uint24(vm.envOr("HOLDER_FEE", uint256(618))), // 0.0618%
            inft: vm.envAddress("INFT"),
            thot: vm.envOr("THOT", address(0)),
            accountRegistry: vm.envOr("ACCOUNT_REGISTRY", address(0)),
            accountImplementation: vm.envOr("ACCOUNT_IMPLEMENTATION", address(0)),
            trustedRouters: routers
        });

        bytes32 initCodeHash =
            keccak256(abi.encodePacked(type(AgentHolderFeeHook).creationCode, abi.encode(manager, cfg)));
        (address predicted, bytes32 salt) = mine(CREATE2_FACTORY, FLAGS, initCodeHash);

        vm.startBroadcast();
        hook = new AgentHolderFeeHook{salt: salt}(manager, cfg);
        vm.stopBroadcast();

        require(address(hook) == predicted, "hook address mismatch");
        console2.log("PoolManager      ", address(manager));
        console2.log("HolderSwapRouter ", address(router));
        console2.log("AgentHolderFeeHook", address(hook));
        console2.logBytes32(salt);
    }

    /// @notice Official v4 PoolManager per chain, from Uniswap/v4-periphery broadcast/01_PoolManager.s.sol/<chainId>/
    ///         run-latest.json, each confirmed with `cast code` (see uniswap/hook/README.md).
    function poolManagerFor(uint256 chainId) public pure returns (address) {
        if (chainId == 11155111) return 0xE03A1074c86CFeDd5C142C4F04F1a1536e203543; // Sepolia
        if (chainId == 84532) return 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408; // Base Sepolia
        if (chainId == 1301) return 0x00B036B58a818B1BC34d502D3fE730Db729e62AC; // Unichain Sepolia
        revert("no PoolManager recorded for this chain");
    }

    function mine(address deployer, uint160 flags, bytes32 initCodeHash) public view returns (address, bytes32) {
        flags &= Hooks.ALL_HOOK_MASK;
        for (uint256 salt; salt < MAX_LOOP; ++salt) {
            address a = address(
                uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash))))
            );
            if (uint160(a) & Hooks.ALL_HOOK_MASK == flags && a.code.length == 0) return (a, bytes32(salt));
        }
        revert("no salt found");
    }
}
