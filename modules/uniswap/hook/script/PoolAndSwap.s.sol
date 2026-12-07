// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";

import {AgentHolderFeeHook} from "../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

/// @notice After DeployAgentHolderFeeHook: creates a dynamic-fee pool on the hook and swaps through the trusted router.
///
///   Pool:  HOOK=0x.. ROUTER=0x.. forge script script/PoolAndSwap.s.sol:CreatePool --rpc-url <rpc> --account <ks>
///          Deploys two test tokens (aUSD, aPAI) minted to the sender, initialises the pool at 1:1 with
///          fee = DYNAMIC_FEE_FLAG and tick spacing 60, and adds liquidity through Uniswap's PoolModifyLiquidityTest.
///   Swap:  HOOK=.. ROUTER=.. TOKEN0=.. TOKEN1=.. [AMOUNT_IN=1e18] forge script script/PoolAndSwap.s.sol:Swap ...
///          Swaps token0 -> token1 through HolderSwapRouter and prints the fee the hook charged this sender.
///   Add --broadcast only when the operator decides to send.
abstract contract PoolBase is Script {
    int24 internal constant TICK_SPACING = 60;

    function liquidityRouterFor(uint256 chainId) internal pure returns (address) {
        // Uniswap/v4-periphery broadcast logs, checked with cast code (uniswap/hook/README.md).
        if (chainId == 11155111) return 0x0C478023803a644c94c4CE1C1e7b9A087e411B0A; // Sepolia
        if (chainId == 84532) return 0x37429cD17Cb1454C34E7F50b09725202Fd533039; // Base Sepolia
        if (chainId == 1301) return 0x5fa728C0A5cfd51BEe4B060773f50554c0C8A7AB; // Unichain Sepolia
        revert("no PoolModifyLiquidityTest recorded for this chain");
    }

    function keyFor(address t0, address t1, address hook) internal pure returns (PoolKey memory) {
        (address a, address b) = t0 < t1 ? (t0, t1) : (t1, t0);
        return PoolKey({
            currency0: Currency.wrap(a),
            currency1: Currency.wrap(b),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(hook)
        });
    }
}

contract CreatePool is PoolBase {
    function run() external returns (address token0, address token1) {
        AgentHolderFeeHook hook = AgentHolderFeeHook(vm.envAddress("HOOK"));
        HolderSwapRouter router = HolderSwapRouter(vm.envAddress("ROUTER"));
        PoolModifyLiquidityTest lp = PoolModifyLiquidityTest(liquidityRouterFor(block.chainid));
        IPoolManager manager = hook.poolManager();
        require(address(router.poolManager()) == address(manager), "router and hook use different PoolManagers");

        vm.startBroadcast();
        MockERC20 a = new MockERC20("AgenticPlace test USD", "aUSD", 18);
        MockERC20 b = new MockERC20("AgenticPlace test PAI", "aPAI", 18);
        PoolKey memory key = keyFor(address(a), address(b), address(hook));
        token0 = Currency.unwrap(key.currency0);
        token1 = Currency.unwrap(key.currency1);
        address me = msg.sender;
        a.mint(me, 1_000_000e18);
        b.mint(me, 1_000_000e18);
        a.approve(address(lp), type(uint256).max);
        b.approve(address(lp), type(uint256).max);
        a.approve(address(router), type(uint256).max);
        b.approve(address(router), type(uint256).max);
        manager.initialize(key, TickMath.getSqrtPriceAtTick(0));
        lp.modifyLiquidity(key, ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: 1e22, salt: 0}), "");
        vm.stopBroadcast();

        console2.log("token0 ", token0);
        console2.log("token1 ", token1);
        console2.log("PoolId");
        console2.logBytes32(keccak256(abi.encode(key)));
    }
}

contract Swap is PoolBase {
    function run() external returns (uint256 amountOut, uint24 fee) {
        AgentHolderFeeHook hook = AgentHolderFeeHook(vm.envAddress("HOOK"));
        HolderSwapRouter router = HolderSwapRouter(vm.envAddress("ROUTER"));
        PoolKey memory key = keyFor(vm.envAddress("TOKEN0"), vm.envAddress("TOKEN1"), address(hook));
        uint128 amountIn = uint128(vm.envOr("AMOUNT_IN", uint256(1e18)));

        vm.startBroadcast();
        fee = hook.feeForSwapper(msg.sender);
        amountOut = router.swapExactIn(
            key, true, amountIn, 0, TickMath.MIN_SQRT_PRICE + 1, block.timestamp + 600, ""
        );
        vm.stopBroadcast();

        console2.log("swapper     ", msg.sender);
        console2.log("isHolder    ", hook.isHolder(msg.sender));
        console2.log("fee (pips)  ", fee);
        console2.log("amountIn    ", amountIn);
        console2.log("amountOut   ", amountOut);
    }
}
