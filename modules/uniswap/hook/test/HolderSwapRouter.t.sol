// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

/// @dev An ERC-20 that, once armed, uses its own transferFrom (called while the router settles the input) to
///      read the router's `msgSender()` and to try a second swap from inside the first.
contract ReenteringToken is MockERC20 {
    HolderSwapRouter public router;
    PoolKey internal _key;
    bool public armed;

    address public senderSeenDuringSwap;
    bool public nestedSwapSucceeded;
    bytes4 public nestedSwapError;

    constructor() MockERC20("Reentering", "RE", 18) {}

    function arm(HolderSwapRouter router_, PoolKey memory key_) external {
        router = router_;
        _key = key_;
        armed = true;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            senderSeenDuringSwap = router.msgSender();
            try router.swapExactIn(_key, true, 1, 0, TickMath.MIN_SQRT_PRICE + 1, type(uint256).max, "") {
                nestedSwapSucceeded = true;
            } catch (bytes memory err) {
                nestedSwapError = bytes4(err);
            }
        }
        return super.transferFrom(from, to, amount);
    }
}

/// @notice HolderSwapRouter on its own, against a v4 PoolManager and a pool with no hook: who pays, who
///         receives, what it refuses, and what it reports through `msgSender()`.
contract HolderSwapRouterTest is Test, Deployers {
    uint128 constant AMOUNT = 1e15;

    HolderSwapRouter router;
    MockERC20 token0;
    MockERC20 token1;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        router = new HolderSwapRouter(manager);
        (key,) = initPoolAndAddLiquidity(currency0, currency1, IHooks(address(0)), 3000, SQRT_PRICE_1_1);

        token0 = MockERC20(Currency.unwrap(currency0));
        token1 = MockERC20(Currency.unwrap(currency1));
        token0.transfer(alice, 1e18);
        token1.transfer(alice, 1e18);
        vm.startPrank(alice);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    function _assertRouterIsEmptyAndIdle() internal view {
        assertEq(token0.balanceOf(address(router)), 0, "router keeps token0");
        assertEq(token1.balanceOf(address(router)), 0, "router keeps token1");
        assertEq(router.msgSender(), address(0), "router still names a swapper");
    }

    // ───── the swap ─────

    function test_swapExactIn_callerPaysAndReceives() public {
        vm.prank(alice);
        uint256 out = router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);

        assertGt(out, 0);
        assertLt(out, AMOUNT); // a 1:1 pool with a 0.30% fee returns less than was paid
        assertEq(token0.balanceOf(alice), 1e18 - AMOUNT);
        assertEq(token1.balanceOf(alice), 1e18 + out);
        _assertRouterIsEmptyAndIdle();
    }

    function test_swapExactIn_oneForZero() public {
        vm.prank(alice);
        uint256 out = router.swapExactIn(key, false, AMOUNT, 0, MAX_PRICE_LIMIT, block.timestamp, ZERO_BYTES);

        assertGt(out, 0);
        assertEq(token1.balanceOf(alice), 1e18 - AMOUNT);
        assertEq(token0.balanceOf(alice), 1e18 + out);
        _assertRouterIsEmptyAndIdle();
    }

    function test_priceLimitReached_callerPaysOnlyWhatThePoolTook() public {
        // The pool's liquidity runs out long before 1e18 is spent, so the swap stops early.
        vm.prank(alice);
        uint256 out = router.swapExactIn(key, true, 1e18, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);

        uint256 paid = 1e18 - token0.balanceOf(alice);
        assertGt(paid, 0);
        assertLt(paid, 1e18);
        assertEq(token1.balanceOf(alice), 1e18 + out);
        _assertRouterIsEmptyAndIdle();
    }

    function testFuzz_swapExactIn_routerKeepsNothing(uint128 amountIn, bool zeroForOne) public {
        amountIn = uint128(bound(amountIn, 1, 1e17));
        (MockERC20 tokenIn, MockERC20 tokenOut) = zeroForOne ? (token0, token1) : (token1, token0);

        vm.prank(alice);
        uint256 out = router.swapExactIn(
            key, zeroForOne, amountIn, 0, zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT, block.timestamp, ZERO_BYTES
        );

        assertLe(1e18 - tokenIn.balanceOf(alice), amountIn);
        assertEq(tokenOut.balanceOf(alice), 1e18 + out);
        _assertRouterIsEmptyAndIdle();
    }

    // ───── what it refuses ─────

    function test_deadlinePassed_reverts() public {
        vm.warp(1000);
        vm.expectRevert(abi.encodeWithSelector(HolderSwapRouter.DeadlinePassed.selector, 999));
        vm.prank(alice);
        router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, 999, ZERO_BYTES);
    }

    function test_deadlineAtThisBlock_isAccepted() public {
        vm.warp(1000);
        vm.prank(alice);
        assertGt(router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, 1000, ZERO_BYTES), 0);
    }

    function test_zeroAmount_reverts() public {
        vm.expectRevert(HolderSwapRouter.ZeroAmount.selector);
        vm.prank(alice);
        router.swapExactIn(key, true, 0, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
    }

    function test_nativeCurrencyPool_refused() public {
        PoolKey memory nativeKey = PoolKey(Currency.wrap(address(0)), currency1, 3000, 60, IHooks(address(0)));
        vm.expectRevert(HolderSwapRouter.NativeCurrencyUnsupported.selector);
        vm.prank(alice);
        router.swapExactIn(nativeKey, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
    }

    function test_outputBelowMinimum_revertsAndMovesNothing() public {
        // Asking for as much out as went in cannot be met once the fee is taken.
        vm.prank(alice);
        try router.swapExactIn(key, true, AMOUNT, AMOUNT, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES) {
            fail();
        } catch (bytes memory err) {
            assertEq(bytes4(err), HolderSwapRouter.InsufficientOutput.selector);
            uint256 amountOut;
            uint256 minAmountOut;
            assembly {
                amountOut := mload(add(err, 0x24))
                minAmountOut := mload(add(err, 0x44))
            }
            assertEq(minAmountOut, AMOUNT);
            assertGt(amountOut, 0);
            assertLt(amountOut, AMOUNT);
        }
        assertEq(token0.balanceOf(alice), 1e18);
        assertEq(token1.balanceOf(alice), 1e18);
        _assertRouterIsEmptyAndIdle();
    }

    function test_outputExactlyAtMinimum_isAccepted() public {
        uint256 snapshot = vm.snapshotState();
        vm.prank(alice);
        uint256 out = router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        vm.revertToState(snapshot);

        vm.prank(alice);
        assertEq(router.swapExactIn(key, true, AMOUNT, uint128(out), MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES), out);
    }

    function test_callerWithoutApproval_reverts() public {
        token0.transfer(bob, 1e18);
        vm.expectRevert();
        vm.prank(bob);
        router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
    }

    function test_unlockCallback_onlyPoolManager() public {
        vm.expectRevert(HolderSwapRouter.NotPoolManager.selector);
        vm.prank(alice);
        router.unlockCallback(abi.encode(alice, key, SWAP_PARAMS, ZERO_BYTES));
    }

    // ───── what it reports ─────

    function test_msgSender_isZeroBetweenSwaps() public {
        assertEq(router.msgSender(), address(0));
        vm.prank(alice);
        router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        assertEq(router.msgSender(), address(0));
    }

    function test_duringASwap_routerNamesItsCaller_andRefusesASecondSwap() public {
        // A pool whose input token calls back into the router while the first swap is being settled.
        ReenteringToken hostile = new ReenteringToken();
        MockERC20 plain = new MockERC20("Plain", "PL", 18);
        hostile.mint(address(this), 2e18);
        plain.mint(address(this), 2e18);
        hostile.approve(address(modifyLiquidityRouter), type(uint256).max);
        plain.approve(address(modifyLiquidityRouter), type(uint256).max);

        bool hostileIsToken0 = address(hostile) < address(plain);
        (Currency c0, Currency c1) = hostileIsToken0
            ? (Currency.wrap(address(hostile)), Currency.wrap(address(plain)))
            : (Currency.wrap(address(plain)), Currency.wrap(address(hostile)));
        (PoolKey memory hostileKey,) = initPoolAndAddLiquidity(c0, c1, IHooks(address(0)), 3000, SQRT_PRICE_1_1);

        hostile.transfer(alice, 1e18);
        vm.prank(alice);
        hostile.approve(address(router), type(uint256).max);

        hostile.arm(router, hostileKey);
        vm.prank(alice);
        uint256 out = router.swapExactIn(
            hostileKey,
            hostileIsToken0,
            AMOUNT,
            0,
            hostileIsToken0 ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT,
            block.timestamp,
            ZERO_BYTES
        );

        assertGt(out, 0); // the outer swap completes
        assertEq(hostile.senderSeenDuringSwap(), alice);
        assertFalse(hostile.nestedSwapSucceeded());
        assertEq(hostile.nestedSwapError(), HolderSwapRouter.Reentrant.selector);
        assertEq(router.msgSender(), address(0));
    }
}
