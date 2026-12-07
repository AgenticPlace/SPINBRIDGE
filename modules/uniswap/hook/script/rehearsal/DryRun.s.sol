// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {Vm, VmSafe} from "forge-std/Vm.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {AgentHolderFeeHook} from "../../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../../src/HolderSwapRouter.sol";
import {DeployAgentHolderFeeHook} from "../DeployAgentHolderFeeHook.s.sol";
import {CreatePool, Swap} from "../PoolAndSwap.s.sol";
import {RehearsalNFT} from "./RehearsalNFT.sol";

/// @notice DRY RUN ONLY. Runs the three operator scripts, unchanged, one after another in a single simulation
///         against the state of a live chain, and checks what they did:
///           1. DeployAgentHolderFeeHook: the router, the mined CREATE2 salt, the hook at an address with the right flags.
///           2. CreatePool: two test tokens, a dynamic-fee pool on the hook, liquidity.
///           3. Swap as a non-holder, then again after the sender is given the stand-in holder token.
///         The fee of each swap is read from the official PoolManager's own Swap event.
///
///   forge script script/rehearsal/DryRun.s.sol --rpc-url <rpc> --sender <address>
///   (script/rehearsal/dry-run.sh wraps this for the three chains the deploy script knows.)
///
/// @dev Nothing is sent: forge simulates in memory, and run() refuses to start when forge was given --broadcast.
///      The holder token is RehearsalNFT, a stand-in that exists only in the simulation.
///      Each operator script is entered by delegatecall, so that inside it msg.sender is the sender forge was
///      given, exactly as when forge runs that script directly.
contract DryRun is Script {
    bytes32 internal constant SWAP_TOPIC =
        keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");

    function run() external {
        require(!vm.isContext(VmSafe.ForgeContext.ScriptBroadcast), "DryRun is a simulation: run it without --broadcast");
        address sender = msg.sender;

        vm.startBroadcast();
        RehearsalNFT nft = new RehearsalNFT();
        vm.stopBroadcast();
        vm.setEnv("INFT", vm.toString(address(nft)));

        // 1. The deploy script.
        DeployAgentHolderFeeHook deployScript = new DeployAgentHolderFeeHook();
        (HolderSwapRouter router, AgentHolderFeeHook hook) = abi.decode(
            _enter(address(deployScript), abi.encodeCall(DeployAgentHolderFeeHook.run, ())),
            (HolderSwapRouter, AgentHolderFeeHook)
        );
        address manager = deployScript.poolManagerFor(block.chainid);
        require(manager.code.length > 0, "no PoolManager code on this chain");
        require(address(hook).code.length > 0 && address(router).code.length > 0, "deploy left no code");
        require(
            uint160(address(hook)) & Hooks.ALL_HOOK_MASK == uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG),
            "hook address flags"
        );
        require(address(hook.poolManager()) == manager, "hook manager");
        require(address(router.poolManager()) == manager, "router manager");
        require(hook.isTrustedRouter(address(router)), "router not trusted");
        require(hook.inft() == address(nft), "hook inft");

        // 2. The pool script.
        vm.setEnv("HOOK", vm.toString(address(hook)));
        vm.setEnv("ROUTER", vm.toString(address(router)));
        (address token0, address token1) =
            abi.decode(_enter(address(new CreatePool()), abi.encodeCall(CreatePool.run, ())), (address, address));
        bytes32 poolId = keccak256(
            abi.encode(
                PoolKey({
                    currency0: Currency.wrap(token0),
                    currency1: Currency.wrap(token1),
                    fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
                    tickSpacing: 60,
                    hooks: IHooks(address(hook))
                })
            )
        );

        // 3. The swap script, as a non-holder and then as a holder.
        vm.setEnv("TOKEN0", vm.toString(token0));
        vm.setEnv("TOKEN1", vm.toString(token1));
        Swap swapScript = new Swap();

        require(!hook.isHolder(sender), "sender already a holder");
        (uint256 outBase, uint24 chargedBase) = _swap(swapScript, manager, poolId);
        require(chargedBase == hook.baseFee(), "non-holder was not charged the base fee");

        vm.startBroadcast();
        nft.mint(sender);
        vm.stopBroadcast();
        require(hook.isHolder(sender), "mint did not make the sender a holder");
        (uint256 outHolder, uint24 chargedHolder) = _swap(swapScript, manager, poolId);
        require(chargedHolder == hook.holderFee(), "holder was not charged the holder fee");

        console2.log("--- dry run summary ---");
        console2.log("chain id                    ", block.chainid);
        console2.log("block                       ", block.number);
        console2.log("sender                      ", sender);
        console2.log("official PoolManager        ", manager);
        console2.log("HolderSwapRouter (simulated)", address(router));
        console2.log("AgentHolderFeeHook (simulated)", address(hook));
        console2.log("hook address low 14 bits    ", uint160(address(hook)) & Hooks.ALL_HOOK_MASK);
        console2.log("pool id");
        console2.logBytes32(poolId);
        console2.log("non-holder swap: fee in the PoolManager Swap event (pips)", chargedBase);
        console2.log("non-holder swap: amount out ", outBase);
        console2.log("holder swap:     fee in the PoolManager Swap event (pips)", chargedHolder);
        console2.log("holder swap:     amount out ", outHolder);
        console2.log("DRY RUN PASSED: nothing was sent to the chain");
    }

    /// @dev Runs the swap script and returns its output amount and the fee the PoolManager logged for this pool.
    function _swap(Swap swapScript, address manager, bytes32 poolId) internal returns (uint256 amountOut, uint24 charged) {
        vm.recordLogs();
        (amountOut,) = abi.decode(_enter(address(swapScript), abi.encodeCall(Swap.run, ())), (uint256, uint24));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == manager && logs[i].topics[0] == SWAP_TOPIC && logs[i].topics[1] == poolId) {
                (,,,,, charged) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                found = true;
            }
        }
        require(found, "no Swap event from the PoolManager for this pool");
    }

    function _enter(address script, bytes memory call) internal returns (bytes memory ret) {
        bool ok;
        (ok, ret) = script.delegatecall(call);
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }
}
