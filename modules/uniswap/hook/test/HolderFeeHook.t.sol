// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {HolderFeeHook} from "../src/HolderFeeHook.sol";
import {IHolderFeeHook} from "../src/interfaces/IHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";
import {MockERC721, TestERC6551Registry, MockERC6551Account} from "./AgentHolderFeeHook.t.sol";

contract RevertingToken {
    function balanceOf(address) external pure returns (uint256) {
        revert("no");
    }
}

/// @notice HolderFeeHook through a real v4 PoolManager: a ladder on a bridged ERC-20 (1 token → 1000 pips,
///         1,000 tokens → 618), and an NFT pass that earns 382.
contract HolderFeeHookTest is Test, Deployers {
    uint24 constant BASE = 1618;
    uint24 constant RUNG1 = 1000;
    uint24 constant RUNG2 = 618;
    uint24 constant PASS = 382;
    uint256 constant MIN1 = 1e18;
    uint256 constant MIN2 = 1000e18;
    uint128 constant AMOUNT = 1e15;
    uint160 constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    HolderFeeHook hook;
    HolderSwapRouter router;
    MockERC20 xtkn;
    MockERC721 pass;
    TestERC6551Registry registry;
    MockERC6551Account accountImpl;
    address alice = makeAddr("alice");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        xtkn = new MockERC20("bridged", "xTKN", 18);
        pass = new MockERC721();
        registry = new TestERC6551Registry();
        accountImpl = new MockERC6551Account();
        router = new HolderSwapRouter(manager);
        hook = _deploy(address(FLAGS ^ (uint160(0x4444) << 144)), _config());
        (key,) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );
        MockERC20(Currency.unwrap(currency0)).transfer(alice, 1e18);
        vm.prank(alice);
        MockERC20(Currency.unwrap(currency0)).approve(address(router), type(uint256).max);
    }

    function _config() internal view returns (HolderFeeHook.Config memory c) {
        c.baseFee = BASE;
        c.holdings = new IHolderFeeHook.Holding[](3);
        c.holdings[0] = IHolderFeeHook.Holding(address(xtkn), MIN1, RUNG1);
        c.holdings[1] = IHolderFeeHook.Holding(address(xtkn), MIN2, RUNG2);
        c.holdings[2] = IHolderFeeHook.Holding(address(pass), 1, PASS);
        c.accountRegistry = address(registry);
        c.accountImplementation = address(accountImpl);
        c.trustedRouters = new address[](1);
        c.trustedRouters[0] = address(router);
    }

    function _try(address where, HolderFeeHook.Config memory cfg) internal returns (bool ok, bytes memory ret) {
        vm.etch(where, abi.encodePacked(type(HolderFeeHook).creationCode, abi.encode(address(manager), cfg)));
        (ok, ret) = where.call("");
        if (ok) vm.etch(where, ret);
    }

    function _deploy(address where, HolderFeeHook.Config memory cfg) internal returns (HolderFeeHook) {
        (bool ok,) = _try(where, cfg);
        require(ok, "constructor reverted");
        return HolderFeeHook(where);
    }

    function _refused(HolderFeeHook.Config memory cfg, bytes memory expected) internal {
        (bool ok, bytes memory ret) = _try(address(FLAGS ^ (uint160(0x7777) << 144)), cfg);
        assertFalse(ok);
        assertEq(ret, expected);
    }

    function _swapFee(address who) internal returns (uint24 fee) {
        vm.recordLogs();
        vm.prank(who);
        router.swapExactIn(key, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                return fee;
            }
        }
        revert("no Swap event");
    }

    // ───── configuration ─────

    function test_settingsAreReadable() public view {
        assertEq(hook.baseFee(), BASE);
        assertEq(hook.holdingCount(), 3);
        IHolderFeeHook.Holding memory h = hook.holding(1);
        assertEq(h.token, address(xtkn));
        assertEq(h.minBalance, MIN2);
        assertEq(h.fee, RUNG2);
        assertEq(hook.holding(3).token, address(0), "past the end is empty");
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS);
        assertTrue(hook.isTrustedRouter(address(router)));
    }

    function test_constructor_refusals() public {
        HolderFeeHook.Config memory c = _config();
        c.baseFee = LPFeeLibrary.MAX_LP_FEE + 1;
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.FeeTooLarge.selector, c.baseFee));

        c = _config();
        c.holdings = new IHolderFeeHook.Holding[](0);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.NoHoldings.selector));

        c = _config();
        c.holdings = new IHolderFeeHook.Holding[](5);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.TooManyHoldings.selector, 5));

        c = _config();
        c.holdings[1].token = address(0);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.ZeroHoldingToken.selector, 1));

        c = _config();
        c.holdings[2].minBalance = 0;
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.ZeroMinBalance.selector, 2));

        c = _config();
        c.holdings[0].fee = BASE + 1;
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.HoldingFeeAboveBaseFee.selector, 0, BASE + 1, BASE));

        c = _config();
        c.accountImplementation = address(0);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.AccountConfigIncomplete.selector));

        c = _config();
        c.trustedRouters = new address[](4);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.TooManyRouters.selector, 4));

        c = _config();
        c.trustedRouters[0] = address(0);
        _refused(c, abi.encodeWithSelector(IHolderFeeHook.ZeroRouter.selector));
    }

    function test_fourHoldings_allRead() public {
        HolderFeeHook.Config memory c = _config();
        IHolderFeeHook.Holding[] memory four = new IHolderFeeHook.Holding[](4);
        for (uint256 i; i < 3; ++i) {
            four[i] = c.holdings[i];
        }
        four[3] = IHolderFeeHook.Holding(address(xtkn), 1e24, 100);
        c.holdings = four;
        HolderFeeHook h = _deploy(address(FLAGS ^ (uint160(0x5555) << 144)), c);
        xtkn.mint(alice, 1e24);
        assertEq(h.feeForSwapper(alice), 100);
        assertTrue(h.meets(3, alice));
        assertFalse(h.meets(4, alice));
    }

    // ───── the ladder, in real swaps ─────

    function test_ladder_inSwaps() public {
        assertEq(_swapFee(alice), BASE, "no holding");
        xtkn.mint(alice, MIN1 - 1);
        assertEq(_swapFee(alice), BASE, "one unit short of the first rung");
        xtkn.mint(alice, 1);
        assertEq(_swapFee(alice), RUNG1, "exactly the first rung");
        xtkn.mint(alice, MIN2 - MIN1);
        assertEq(_swapFee(alice), RUNG2, "exactly the second rung");
        pass.mint(alice);
        assertEq(_swapFee(alice), PASS, "the lowest fee among the holdings met");
        vm.prank(alice);
        xtkn.transfer(address(0xdead), MIN2);
        assertEq(_swapFee(alice), PASS, "the pass alone");
    }

    function test_orderOfHoldingsDoesNotMatter() public {
        HolderFeeHook.Config memory c = _config();
        (c.holdings[0], c.holdings[2]) = (c.holdings[2], c.holdings[0]);
        HolderFeeHook h = _deploy(address(FLAGS ^ (uint160(0x6666) << 144)), c);
        xtkn.mint(alice, MIN2);
        assertEq(h.feeForSwapper(alice), RUNG2);
    }

    function testFuzz_feeIsTheLowestMet(uint256 bal, bool hasPass) public {
        bal = bound(bal, 0, 1e30);
        xtkn.mint(alice, bal);
        if (hasPass) pass.mint(alice);
        uint24 want = BASE;
        if (bal >= MIN1) want = RUNG1;
        if (bal >= MIN2) want = RUNG2;
        if (hasPass) want = PASS;
        assertEq(hook.feeForSwapper(alice), want);
        assertEq(hook.isHolder(alice), want != BASE);
        assertLe(hook.feeForSwapper(alice), BASE);
    }

    // ───── who is judged ─────

    function test_zeroAddressAndStrangers_payBase() public {
        assertEq(hook.feeForSwapper(address(0)), BASE);
        assertFalse(hook.isHolder(address(0)));
        assertFalse(hook.meets(0, address(0)));
        assertEq(hook.resolveSwapper(address(router)), address(0), "the router names nobody between swaps");
        assertEq(hook.resolveSwapper(alice), alice);
    }

    function test_boundAccount_meetsOnlyAOneTokenHolding() public {
        uint256 id = pass.mint(alice);
        address acct = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(pass), id);
        assertEq(hook.feeForSwapper(acct), PASS, "the account of a pass stands for its holder");
        assertTrue(hook.meets(2, acct));

        // an account bound to an id of the ERC-20's address proves no balance: the ladder is not met
        address fake = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(xtkn), 1);
        assertEq(hook.feeForSwapper(fake), BASE);

        address other = registry.createAccount(address(0xBEEF), bytes32(0), block.chainid, address(pass), id);
        assertEq(hook.feeForSwapper(other), BASE, "another implementation is not trusted");
    }

    function test_tokenThatReverts_isNoHolding_andSwapsStillRun() public {
        HolderFeeHook.Config memory c = _config();
        c.holdings[0].token = address(new RevertingToken());
        HolderFeeHook h = _deploy(address(FLAGS ^ (uint160(0x8888) << 144)), c);
        assertEq(h.feeForSwapper(alice), BASE);
        xtkn.mint(alice, MIN2);
        assertEq(h.feeForSwapper(alice), RUNG2, "the other holdings still count");
    }

    function test_staticFeePool_refused() public {
        vm.expectRevert();
        initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
    }
}
