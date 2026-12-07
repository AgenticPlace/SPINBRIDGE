// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {AgentHolderFeeHook} from "../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

/// @notice The SPINBRIDGE case: the pool trades a token that arrived over the bridge, and the holding the hook
///         recognises is a balance of an ERC-20 (here the bridged token itself), not an NFT. The hook asks only
///         `balanceOf(who) > 0`, which ERC-20 and ERC-721 answer alike. Fees are the golden pair: 1618 and 618 pips.
/// @author Professor Codephreak
contract BridgedTokenPoolTest is Test, Deployers {
    uint24 constant BASE_FEE = 1618; // 0.1618%
    uint24 constant HOLDER_FEE = 618; // 0.0618%
    uint128 constant AMOUNT = 1e15;
    uint160 constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    AgentHolderFeeHook hook;
    HolderSwapRouter router;
    MockERC20 holding; // stands for a token minted by the bridge on this chain (a SpinXERC20)

    address holder = makeAddr("holder");
    address stranger = makeAddr("stranger");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        holding = new MockERC20("bridged", "xTKN", 18);
        router = new HolderSwapRouter(manager);

        address[] memory routers = new address[](1);
        routers[0] = address(router);
        AgentHolderFeeHook.Config memory cfg = AgentHolderFeeHook.Config({
            baseFee: BASE_FEE,
            holderFee: HOLDER_FEE,
            inft: address(holding),
            thot: address(0),
            accountRegistry: address(0),
            accountImplementation: address(0),
            trustedRouters: routers
        });
        address where = address(FLAGS ^ (uint160(0x4444) << 144));
        vm.etch(where, abi.encodePacked(type(AgentHolderFeeHook).creationCode, abi.encode(address(manager), cfg)));
        (bool ok, bytes memory runtime) = where.call("");
        require(ok, "hook constructor reverted");
        vm.etch(where, runtime);
        hook = AgentHolderFeeHook(where);

        (key,) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );
        _fund(holder);
        _fund(stranger);
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e18);
        vm.prank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(router), type(uint256).max);
    }

    function _swap(address who) internal returns (uint24 fee, uint256 out) {
        vm.recordLogs();
        vm.prank(who);
        out = router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                return (fee, out);
            }
        }
        revert("no Swap event");
    }

    function test_noBalance_paysTheBaseFee() public {
        (uint24 fee,) = _swap(stranger);
        assertEq(fee, BASE_FEE);
        assertEq(hook.feeForSwapper(stranger), BASE_FEE);
    }

    function test_anyBalanceOfTheBridgedToken_paysTheHolderFee() public {
        holding.mint(holder, 1); // one base unit is a holding
        (uint24 fee,) = _swap(holder);
        assertEq(fee, HOLDER_FEE);
    }

    function test_theDiscountEndsWhenTheBalanceDoes() public {
        holding.mint(holder, 5e18);
        (uint24 a,) = _swap(holder);
        vm.prank(holder);
        holding.transfer(stranger, 5e18); // for example: sent back over the bridge, which burns it
        (uint24 b,) = _swap(holder);
        (uint24 c,) = _swap(stranger);
        assertEq(a, HOLDER_FEE);
        assertEq(b, BASE_FEE);
        assertEq(c, HOLDER_FEE, "an ERC-20 holding moves freely, and the discount moves with it");
    }

    function test_holderReceivesMoreForTheSameInput() public {
        uint256 snap = vm.snapshotState();
        (, uint256 outStranger) = _swap(stranger);
        vm.revertToState(snap);
        holding.mint(holder, 1e18);
        (, uint256 outHolder) = _swap(holder);
        assertGt(outHolder, outStranger);
    }
}
