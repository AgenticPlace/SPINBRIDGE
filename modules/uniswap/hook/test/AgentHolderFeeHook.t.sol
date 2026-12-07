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
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";

import {AgentHolderFeeHook} from "../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";

// ─────────────────────────────── test doubles ───────────────────────────────

/// @dev Stands in for iNFT_7857 / THOT: the hook only calls balanceOf, the account mock calls ownerOf.
contract MockERC721 {
    mapping(uint256 => address) public ownerOf;
    mapping(address => uint256) public balanceOf;
    uint256 public nextId = 1;

    function mint(address to) external returns (uint256 id) {
        id = nextId++;
        ownerOf[id] = to;
        balanceOf[to]++;
    }
}

/// @dev The ERC-6551 registry's address derivation, byte for byte as contracts/inft4/src/ERC6551Registry.sol:17-68.
contract TestERC6551Registry {
    function createAccount(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        returns (address account_)
    {
        bytes memory code = abi.encodePacked(
            hex"3d60ad80600a3d3981f3363d3d373d3d3d363d73",
            implementation,
            hex"5af43d82803e903d91602b57fd5bf3",
            abi.encode(salt, chainId, tokenContract, tokenId)
        );
        assembly {
            account_ := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(account_ != address(0), "create2 failed");
    }
}

/// @dev A token-bound account: whoever holds the bound token may make it call anything (like iNFTAccount.execute).
contract MockERC6551Account {
    function token() public view returns (uint256 chainId, address tokenContract, uint256 tokenId) {
        bytes memory footer = new bytes(0x60);
        assembly {
            extcodecopy(address(), add(footer, 0x20), 0x4d, 0x60)
        }
        return abi.decode(footer, (uint256, address, uint256));
    }

    function execute(address to, bytes calldata data) external returns (bytes memory ret) {
        (, address tokenContract, uint256 tokenId) = token();
        require(msg.sender == MockERC721(tokenContract).ownerOf(tokenId), "not holder");
        bool ok;
        (ok, ret) = to.call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }
}

// ─────────────────────────────── the tests ───────────────────────────────

contract AgentHolderFeeHookTest is Test, Deployers {
    uint24 constant BASE_FEE = 3000; // 0.30%
    uint24 constant HOLDER_FEE = 500; // 0.05%
    uint128 constant AMOUNT = 1e15;

    uint160 constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);
    address constant HOOK_ADDR = address(FLAGS ^ (uint160(0x4444) << 144));

    AgentHolderFeeHook hook;
    HolderSwapRouter router; // trusted
    HolderSwapRouter untrustedRouter; // same code, not on the hook's list
    MockERC721 inft;
    MockERC721 thot;
    MockERC721 otherNft;
    TestERC6551Registry registry;
    MockERC6551Account accountImpl;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        inft = new MockERC721();
        thot = new MockERC721();
        otherNft = new MockERC721();
        registry = new TestERC6551Registry();
        accountImpl = new MockERC6551Account();
        router = new HolderSwapRouter(manager);
        untrustedRouter = new HolderSwapRouter(manager);

        address[] memory routers = new address[](1);
        routers[0] = address(router);
        hook = _deployHook(HOOK_ADDR, _config(routers));

        (key,) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );

        _fund(alice);
        _fund(bob);
    }

    // ───── helpers ─────

    function _config(address[] memory routers) internal view returns (AgentHolderFeeHook.Config memory) {
        return AgentHolderFeeHook.Config({
            baseFee: BASE_FEE,
            holderFee: HOLDER_FEE,
            inft: address(inft),
            thot: address(thot),
            accountRegistry: address(registry),
            accountImplementation: address(accountImpl),
            trustedRouters: routers
        });
    }

    /// @dev forge-std deployCodeTo, inlined so a constructor revert's selector can be inspected.
    function _tryDeploy(address where, AgentHolderFeeHook.Config memory cfg)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.etch(where, abi.encodePacked(type(AgentHolderFeeHook).creationCode, abi.encode(address(manager), cfg)));
        (ok, ret) = where.call("");
        if (ok) vm.etch(where, ret);
    }

    function _deployHook(address where, AgentHolderFeeHook.Config memory cfg) internal returns (AgentHolderFeeHook) {
        (bool ok,) = _tryDeploy(where, cfg);
        require(ok, "hook constructor reverted");
        return AgentHolderFeeHook(where);
    }

    function _expectConstructorRevert(AgentHolderFeeHook.Config memory cfg, bytes memory expected) internal {
        (bool ok, bytes memory ret) = _tryDeploy(address(FLAGS ^ (uint160(0x7777) << 144)), cfg);
        assertFalse(ok, "constructor should revert");
        assertEq(ret, expected);
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e18);
        MockERC20(Currency.unwrap(currency1)).transfer(who, 1e18);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(router), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(untrustedRouter), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev The fee the PoolManager actually charged, read from its Swap event.
    function _feeFromLogs() internal returns (uint24 fee) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                return fee;
            }
        }
        revert("no Swap event");
    }

    function _swapVia(HolderSwapRouter r, address who, PoolKey memory k) internal returns (uint24 fee, uint256 out) {
        vm.recordLogs();
        vm.prank(who);
        out = r.swapExactIn(k, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        fee = _feeFromLogs();
    }

    // ───── configuration ─────

    function test_permissions_matchAddressFlags() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.afterInitialize);
        assertTrue(p.beforeSwap);
        assertFalse(p.beforeSwapReturnDelta);
        assertFalse(p.afterSwap);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS);
    }

    function test_immutables() public view {
        assertEq(hook.baseFee(), BASE_FEE);
        assertEq(hook.holderFee(), HOLDER_FEE);
        assertEq(hook.inft(), address(inft));
        assertEq(hook.thot(), address(thot));
        assertEq(hook.trustedRouter0(), address(router));
        assertEq(hook.trustedRouter1(), address(0));
        assertTrue(hook.isTrustedRouter(address(router)));
        assertFalse(hook.isTrustedRouter(address(untrustedRouter)));
        assertFalse(hook.isTrustedRouter(address(0)));
    }

    function test_constructor_rejectsHolderFeeAboveBase() public {
        AgentHolderFeeHook.Config memory cfg = _config(new address[](0));
        cfg.holderFee = BASE_FEE + 1;
        _expectConstructorRevert(
            cfg, abi.encodeWithSelector(AgentHolderFeeHook.HolderFeeAboveBaseFee.selector, BASE_FEE + 1, BASE_FEE)
        );
    }

    function test_constructor_rejectsFeeAboveMax() public {
        AgentHolderFeeHook.Config memory cfg = _config(new address[](0));
        cfg.baseFee = LPFeeLibrary.MAX_LP_FEE + 1;
        _expectConstructorRevert(
            cfg, abi.encodeWithSelector(AgentHolderFeeHook.FeeTooLarge.selector, LPFeeLibrary.MAX_LP_FEE + 1)
        );
    }

    function test_constructor_rejectsZeroINFT() public {
        AgentHolderFeeHook.Config memory cfg = _config(new address[](0));
        cfg.inft = address(0);
        _expectConstructorRevert(cfg, abi.encodeWithSelector(AgentHolderFeeHook.ZeroINFT.selector));
    }

    function test_constructor_rejectsHalfAccountConfig() public {
        AgentHolderFeeHook.Config memory cfg = _config(new address[](0));
        cfg.accountImplementation = address(0);
        _expectConstructorRevert(cfg, abi.encodeWithSelector(AgentHolderFeeHook.AccountConfigIncomplete.selector));
    }

    function test_constructor_rejectsTooManyRouters() public {
        _expectConstructorRevert(
            _config(new address[](4)), abi.encodeWithSelector(AgentHolderFeeHook.TooManyRouters.selector, 4)
        );
    }

    function test_constructor_rejectsZeroRouter() public {
        _expectConstructorRevert(
            _config(new address[](1)), abi.encodeWithSelector(AgentHolderFeeHook.ZeroRouter.selector)
        );
    }

    function test_beforeSwap_onlyPoolManager() public {
        SwapParams memory params = SWAP_PARAMS;
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.beforeSwap(address(this), key, params, ZERO_BYTES);
    }

    function test_initialize_staticFeePool_reverts() public {
        PoolKey memory staticKey = PoolKey(currency0, currency1, 3000, 60, IHooks(address(hook)));
        // BaseOverrideFee._afterInitialize reverts NotDynamicFee; the PoolManager wraps it.
        vm.expectRevert();
        manager.initialize(staticKey, SQRT_PRICE_1_1);
    }

    // ───── fees through the trusted router ─────

    function test_nonHolder_paysBaseFee() public {
        (uint24 fee,) = _swapVia(router, alice, key);
        assertEq(fee, BASE_FEE);
    }

    function test_inftHolder_paysHolderFee() public {
        inft.mint(alice);
        (uint24 fee,) = _swapVia(router, alice, key);
        assertEq(fee, HOLDER_FEE);
    }

    function test_thotHolder_paysHolderFee() public {
        thot.mint(alice);
        (uint24 fee,) = _swapVia(router, alice, key);
        assertEq(fee, HOLDER_FEE);
    }

    function test_otherNftHolder_paysBaseFee() public {
        otherNft.mint(alice);
        (uint24 fee,) = _swapVia(router, alice, key);
        assertEq(fee, BASE_FEE);
    }

    function test_holderReceivesMoreForSameTrade() public {
        // Two identical pools, so neither swap moves the other's price.
        (PoolKey memory keyB,) =
            initPool(currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, int24(10), SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(keyB, LIQUIDITY_PARAMS, ZERO_BYTES);

        inft.mint(alice);
        (, uint256 outHolder) = _swapVia(router, alice, key);
        (, uint256 outPlain) = _swapVia(router, bob, keyB);
        assertGt(outHolder, outPlain);
    }

    function test_routerReportsNobodyOutsideASwap() public view {
        assertEq(router.msgSender(), address(0));
        assertEq(hook.resolveSwapper(address(router)), address(0));
    }

    // ───── the swapper is resolved, not assumed ─────

    function test_untrustedRouter_isNotBelieved() public {
        // Alice holds an iNFT and the untrusted router would report her honestly, but the hook never asks it.
        inft.mint(alice);
        (uint24 fee,) = _swapVia(untrustedRouter, alice, key);
        assertEq(fee, BASE_FEE);
    }

    function test_untrustedSender_isJudgedAsItself() public {
        // A contract that holds an iNFT and swaps itself gets the discount (and so does anyone it serves:
        // documented in the README, "Risks").
        inft.mint(address(untrustedRouter));
        (uint24 fee,) = _swapVia(untrustedRouter, bob, key);
        assertEq(fee, HOLDER_FEE);
    }

    function test_poolSwapTest_holderCallerStillPaysBase() public {
        // PoolSwapTest has no msgSender(); the hook sees only the router, which holds nothing.
        inft.mint(address(this));
        vm.recordLogs();
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(uint256(AMOUNT)), sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ZERO_BYTES
        );
        assertEq(_feeFromLogs(), BASE_FEE);
    }

    function test_trustedRouterWithoutCode_resolvesToZero() public {
        address[] memory routers = new address[](1);
        routers[0] = makeAddr("eoa-router");
        AgentHolderFeeHook h = _deployHook(address(FLAGS ^ (uint160(0x5555) << 144)), _config(routers));
        assertEq(h.resolveSwapper(routers[0]), address(0));
        assertEq(h.feeForSwapper(address(0)), BASE_FEE);
    }

    function testFuzz_untrustedSender_resolvesToItself(address sender) public view {
        vm.assume(sender != address(router) && sender != address(0));
        assertEq(hook.resolveSwapper(sender), sender);
    }

    // ───── the agent treasury: an ERC-6551 account of an iNFT ─────

    function _treasury(address impl, address tokenContract, uint256 tokenId) internal returns (MockERC6551Account a) {
        a = MockERC6551Account(registry.createAccount(impl, bytes32(0), block.chainid, tokenContract, tokenId));
        MockERC20(Currency.unwrap(currency0)).transfer(address(a), 1e18);
        vm.prank(alice);
        a.execute(
            Currency.unwrap(currency0),
            abi.encodeWithSignature("approve(address,uint256)", address(router), type(uint256).max)
        );
    }

    function _treasurySwap(MockERC6551Account a) internal returns (uint24) {
        PoolKey memory k = key;
        vm.recordLogs();
        vm.prank(alice);
        a.execute(
            address(router),
            abi.encodeWithSelector(
                HolderSwapRouter.swapExactIn.selector, k, true, AMOUNT, uint128(0), MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES
            )
        );
        return _feeFromLogs();
    }

    function test_boundAccountOfINFT_paysHolderFee() public {
        uint256 id = inft.mint(alice);
        MockERC6551Account a = _treasury(address(accountImpl), address(inft), id);
        assertEq(inft.balanceOf(address(a)), 0); // the account holds earnings, not the iNFT
        assertTrue(hook.isHolder(address(a)));
        assertEq(_treasurySwap(a), HOLDER_FEE);
    }

    function test_boundAccountOfOtherNft_paysBaseFee() public {
        uint256 id = otherNft.mint(alice);
        MockERC6551Account a = _treasury(address(accountImpl), address(otherNft), id);
        assertFalse(hook.isHolder(address(a)));
        assertEq(_treasurySwap(a), BASE_FEE);
    }

    function test_boundAccountWithUntrustedImplementation_paysBaseFee() public {
        MockERC6551Account rogueImpl = new MockERC6551Account();
        uint256 id = inft.mint(alice);
        MockERC6551Account a = _treasury(address(rogueImpl), address(inft), id);
        assertFalse(hook.isHolder(address(a)));
        assertEq(_treasurySwap(a), BASE_FEE);
    }
}
