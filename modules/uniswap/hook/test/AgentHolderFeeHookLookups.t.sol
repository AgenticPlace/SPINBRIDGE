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

import {AgentHolderFeeHook, IMsgSender} from "../src/AgentHolderFeeHook.sol";
import {HolderSwapRouter} from "../src/HolderSwapRouter.sol";
import {MockERC721, TestERC6551Registry, MockERC6551Account} from "./AgentHolderFeeHook.t.sol";

// ─────────────────────────────── hostile and odd tokens ───────────────────────────────

/// @dev balanceOf always reverts.
contract RevertingToken {
    function balanceOf(address) external pure returns (uint256) {
        revert("no");
    }
}

/// @dev balanceOf never returns: it spends all the gas it is given.
contract GasBurningToken {
    function balanceOf(address) external view returns (uint256 i) {
        while (gasleft() > 0) ++i;
    }
}

/// @dev Answers every call with 31 bytes of ones: one byte short of a word.
contract ShortReturnToken {
    fallback() external {
        assembly {
            mstore(0x00, not(0))
            return(0x00, 31)
        }
    }
}

/// @dev Answers every call with two words: 1, then a word of ones.
contract LongReturnToken {
    fallback() external {
        assembly {
            mstore(0x00, 1)
            mstore(0x20, not(0))
            return(0x00, 0x40)
        }
    }
}

/// @dev An ERC-721-shaped token whose tokens can be handed on.
contract MovableNFT {
    mapping(uint256 => address) public ownerOf;
    mapping(address => uint256) public balanceOf;
    uint256 public nextId = 1;

    function mint(address to) external returns (uint256 id) {
        id = nextId++;
        ownerOf[id] = to;
        balanceOf[to]++;
    }

    function move(uint256 id, address to) external {
        require(msg.sender == ownerOf[id], "not holder");
        balanceOf[msg.sender]--;
        balanceOf[to]++;
        ownerOf[id] = to;
    }
}

// ─────────────────────────────── the tests ───────────────────────────────

/// @notice The hook's external lookups and its ERC-6551 account check at their edges: tokens and routers that
///         revert, burn gas or answer with the wrong shape; optional configuration left unset; and accounts that
///         are almost, but not exactly, the registry's account for a holder token.
contract AgentHolderFeeHookLookupsTest is Test, Deployers {
    uint24 constant BASE_FEE = 3000;
    uint24 constant HOLDER_FEE = 500;
    uint128 constant AMOUNT = 1e15;

    uint160 constant FLAGS = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);

    HolderSwapRouter router;
    MockERC721 inft;
    MockERC721 thot;
    TestERC6551Registry registry;
    MockERC6551Account accountImpl;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        inft = new MockERC721();
        thot = new MockERC721();
        registry = new TestERC6551Registry();
        accountImpl = new MockERC6551Account();
        router = new HolderSwapRouter(manager);

        _fund(alice);
        _fund(bob);
    }

    // ───── helpers ─────

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e18);
        vm.prank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(router), type(uint256).max);
    }

    /// @dev The full configuration: both tokens, the account path, and HolderSwapRouter as the one trusted router.
    function _config() internal view returns (AgentHolderFeeHook.Config memory cfg) {
        address[] memory routers = new address[](1);
        routers[0] = address(router);
        cfg = AgentHolderFeeHook.Config({
            baseFee: BASE_FEE,
            holderFee: HOLDER_FEE,
            inft: address(inft),
            thot: address(thot),
            accountRegistry: address(registry),
            accountImplementation: address(accountImpl),
            trustedRouters: routers
        });
    }

    /// @dev An address whose low 14 bits are exactly the hook's flags; `tag` keeps several hooks apart.
    function _hookAddress(uint16 tag) internal pure returns (address) {
        return address(FLAGS ^ (uint160(tag) << 144));
    }

    /// @dev Runs the hook's creation code at `where` (as forge-std's deployCodeTo does) and returns the outcome.
    function _tryDeploy(address where, AgentHolderFeeHook.Config memory cfg)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.etch(where, abi.encodePacked(type(AgentHolderFeeHook).creationCode, abi.encode(address(manager), cfg)));
        (ok, ret) = where.call("");
        if (ok) vm.etch(where, ret);
    }

    function _hook(uint16 tag, AgentHolderFeeHook.Config memory cfg) internal returns (AgentHolderFeeHook h) {
        (bool ok,) = _tryDeploy(_hookAddress(tag), cfg);
        require(ok, "hook constructor reverted");
        h = AgentHolderFeeHook(_hookAddress(tag));
    }

    function _pool(AgentHolderFeeHook h) internal returns (PoolKey memory k) {
        (k,) = initPoolAndAddLiquidity(
            currency0, currency1, IHooks(address(h)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1
        );
    }

    /// @dev The fee the PoolManager charged, read from its Swap event.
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

    function _swap(address who, PoolKey memory k) internal returns (uint24) {
        vm.recordLogs();
        vm.prank(who);
        router.swapExactIn(k, true, AMOUNT, 0, MIN_PRICE_LIMIT, block.timestamp, ZERO_BYTES);
        return _feeFromLogs();
    }

    /// @dev A hook whose iNFT is `token`, with a pool, swapped once by alice.
    function _swapWithInft(uint16 tag, address token) internal returns (AgentHolderFeeHook h, uint24 fee) {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.inft = token;
        h = _hook(tag, cfg);
        fee = _swap(alice, _pool(h));
    }

    // ───── a holder token that misbehaves costs the discount, never the swap ─────

    function test_inftBalanceOfReverts_baseFee_swapCompletes() public {
        (AgentHolderFeeHook h, uint24 fee) = _swapWithInft(0x1001, address(new RevertingToken()));
        assertEq(fee, BASE_FEE);
        assertFalse(h.isHolder(alice));
    }

    function test_inftWithoutCode_baseFee_swapCompletes() public {
        (AgentHolderFeeHook h, uint24 fee) = _swapWithInft(0x1002, makeAddr("no-code-here"));
        assertEq(fee, BASE_FEE);
        assertFalse(h.isHolder(alice));
    }

    function test_inftReturnsLessThanAWord_baseFee_swapCompletes() public {
        (AgentHolderFeeHook h, uint24 fee) = _swapWithInft(0x1003, address(new ShortReturnToken()));
        assertEq(fee, BASE_FEE);
        assertFalse(h.isHolder(alice));
    }

    function test_inftBurnsItsGas_baseFee_swapCompletes_andTheCostIsCapped() public {
        (AgentHolderFeeHook h, uint24 fee) = _swapWithInft(0x1004, address(new GasBurningToken()));
        assertEq(fee, BASE_FEE);

        uint256 before = gasleft();
        bool holder = h.isHolder(alice);
        uint256 used = before - gasleft();
        assertFalse(holder);
        // One capped lookup (50,000 gas) is lost to the token; the THOT lookup and the account check are cheap.
        assertGt(used, 50_000);
        assertLt(used, 80_000);
    }

    function test_inftReturnsMoreThanAWord_onlyTheFirstWordIsRead() public {
        (AgentHolderFeeHook h, uint24 fee) = _swapWithInft(0x1005, address(new LongReturnToken()));
        assertEq(fee, HOLDER_FEE);
        assertTrue(h.isHolder(alice));
    }

    // ───── trusted routers ─────

    function test_trustedRouterWithoutMsgSender_resolvesToNobody_baseFee() public {
        // v4-core's PoolSwapTest has no msgSender(). Trusting it gives nobody the discount, holder or not.
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.trustedRouters[0] = address(swapRouter);
        AgentHolderFeeHook h = _hook(0x2001, cfg);
        PoolKey memory k = _pool(h);
        assertEq(h.resolveSwapper(address(swapRouter)), address(0));

        inft.mint(address(this));
        inft.mint(address(swapRouter));
        vm.recordLogs();
        swapRouter.swap(
            k,
            SwapParams({zeroForOne: true, amountSpecified: -int256(uint256(AMOUNT)), sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ZERO_BYTES
        );
        assertEq(_feeFromLogs(), BASE_FEE);
    }

    function test_trustedRouterReturnsMoreThanAnAddress_resolvesToNobody() public {
        AgentHolderFeeHook h = _hook(0x2002, _config());
        inft.mint(alice);
        // Alice's address with one bit set above bit 159.
        vm.mockCall(
            address(router),
            abi.encodeWithSelector(IMsgSender.msgSender.selector),
            abi.encode((uint256(1) << 160) | uint160(alice))
        );
        assertEq(h.resolveSwapper(address(router)), address(0));
    }

    function test_trustedRouterIsBelieved_whateverItReports() public {
        // The trust the README's "Risks" describes: bob swaps, the trusted router names alice, alice's fee applies.
        AgentHolderFeeHook h = _hook(0x2003, _config());
        PoolKey memory k = _pool(h);
        inft.mint(alice);
        assertEq(_swap(bob, k), BASE_FEE);

        vm.mockCall(address(router), abi.encodeWithSelector(IMsgSender.msgSender.selector), abi.encode(alice));
        assertEq(_swap(bob, k), HOLDER_FEE);
    }

    function test_threeTrustedRouters_allRecognised() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        address[] memory routers = new address[](3);
        routers[0] = address(router);
        routers[1] = makeAddr("router-1");
        routers[2] = makeAddr("router-2");
        cfg.trustedRouters = routers;
        AgentHolderFeeHook h = _hook(0x2004, cfg);

        assertEq(h.trustedRouter0(), routers[0]);
        assertEq(h.trustedRouter1(), routers[1]);
        assertEq(h.trustedRouter2(), routers[2]);
        assertTrue(h.isTrustedRouter(routers[0]) && h.isTrustedRouter(routers[1]) && h.isTrustedRouter(routers[2]));
        assertFalse(h.isTrustedRouter(makeAddr("router-3")));
    }

    function test_noTrustedRouters_everySenderIsJudgedAsItself() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.trustedRouters = new address[](0);
        AgentHolderFeeHook h = _hook(0x2005, cfg);
        PoolKey memory k = _pool(h);

        assertFalse(h.isTrustedRouter(address(router)));
        assertEq(h.resolveSwapper(address(router)), address(router));
        inft.mint(alice);
        assertEq(_swap(alice, k), BASE_FEE); // the router is judged, and it holds nothing
    }

    // ───── fees ─────

    function test_feeForSwapper_matchesTheFeeCharged() public {
        AgentHolderFeeHook h = _hook(0x3001, _config());
        PoolKey memory k = _pool(h);
        inft.mint(alice);

        assertEq(h.feeForSwapper(alice), HOLDER_FEE);
        assertEq(h.feeForSwapper(bob), BASE_FEE);
        assertEq(_swap(alice, k), h.feeForSwapper(alice));
        assertEq(_swap(bob, k), h.feeForSwapper(bob));
    }

    function test_zeroHolderFee_holderSwapsFree() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.holderFee = 0;
        AgentHolderFeeHook h = _hook(0x3002, cfg);
        PoolKey memory k = _pool(h);
        inft.mint(alice);

        assertEq(_swap(alice, k), 0);
        assertEq(_swap(bob, k), BASE_FEE);
    }

    function test_equalFees_areAccepted() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.holderFee = BASE_FEE;
        AgentHolderFeeHook h = _hook(0x3003, cfg);
        inft.mint(alice);
        assertEq(h.feeForSwapper(alice), BASE_FEE);
    }

    function test_baseFeeAtTheMaximum_isAccepted() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.baseFee = LPFeeLibrary.MAX_LP_FEE;
        assertEq(_hook(0x3004, cfg).baseFee(), LPFeeLibrary.MAX_LP_FEE);
    }

    function test_holderStatusIsReadAtEachSwap() public {
        MovableNFT nft = new MovableNFT();
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.inft = address(nft);
        AgentHolderFeeHook h = _hook(0x3005, cfg);
        PoolKey memory k = _pool(h);

        uint256 id = nft.mint(alice);
        assertEq(_swap(alice, k), HOLDER_FEE);
        vm.prank(alice);
        nft.move(id, bob);
        assertEq(_swap(alice, k), BASE_FEE);
        assertEq(_swap(bob, k), HOLDER_FEE);
    }

    function testFuzz_feeForSwapper_isOneOfTheTwoFees(address who, bool mintInft, bool mintThot) public {
        AgentHolderFeeHook h = _hook(0x3006, _config());
        vm.assume(who != address(0));
        if (mintInft) inft.mint(who);
        if (mintThot) thot.mint(who);

        bool holder = h.isHolder(who);
        if (mintInft || mintThot) assertTrue(holder);
        assertEq(h.feeForSwapper(who), holder ? HOLDER_FEE : BASE_FEE);
    }

    function test_zeroAddress_isNeverAHolder() public {
        AgentHolderFeeHook h = _hook(0x3007, _config());
        inft.mint(address(0));
        thot.mint(address(0));
        assertFalse(h.isHolder(address(0)));
        assertEq(h.feeForSwapper(address(0)), BASE_FEE);
    }

    // ───── optional configuration left unset ─────

    function test_thotUnset_thotHolderPaysBaseFee() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.thot = address(0);
        AgentHolderFeeHook h = _hook(0x4001, cfg);
        PoolKey memory k = _pool(h);

        thot.mint(alice);
        assertEq(_swap(alice, k), BASE_FEE);

        // With no THOT configured, an account bound to "the token at address zero" is not a holder either.
        address a = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(0), 1);
        assertFalse(h.isHolder(a));
        // Nor is the account of a THOT token.
        uint256 id = thot.mint(alice);
        assertFalse(h.isHolder(registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(thot), id)));
    }

    function test_accountPathUnset_boundAccountPaysBaseFee() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.accountRegistry = address(0);
        cfg.accountImplementation = address(0);
        AgentHolderFeeHook h = _hook(0x4002, cfg);

        uint256 id = inft.mint(alice);
        address a = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(inft), id);
        assertFalse(h.isHolder(a));
        assertEq(h.feeForSwapper(a), BASE_FEE);
        assertTrue(h.isHolder(alice)); // holding the token directly still counts
    }

    function test_registryWithoutImplementation_rejected() public {
        AgentHolderFeeHook.Config memory cfg = _config();
        cfg.accountRegistry = address(0);
        (bool ok, bytes memory ret) = _tryDeploy(_hookAddress(0x4003), cfg);
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(AgentHolderFeeHook.AccountConfigIncomplete.selector));
    }

    // ───── the ERC-6551 account check ─────

    function test_boundAccountOfTHOT_isAHolder() public {
        AgentHolderFeeHook h = _hook(0x5001, _config());
        uint256 id = thot.mint(alice);
        address a = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(thot), id);
        assertEq(thot.balanceOf(a), 0);
        assertTrue(h.isHolder(a));
    }

    function test_boundAccountWithAnySalt_isAHolder() public {
        AgentHolderFeeHook h = _hook(0x5002, _config());
        uint256 id = inft.mint(alice);
        address a =
            registry.createAccount(address(accountImpl), keccak256("another salt"), block.chainid, address(inft), id);
        assertTrue(h.isHolder(a));
    }

    function test_boundAccountForAnotherChain_isNotAHolder() public {
        AgentHolderFeeHook h = _hook(0x5003, _config());
        uint256 id = inft.mint(alice);
        address a = registry.createAccount(address(accountImpl), bytes32(0), block.chainid + 1, address(inft), id);
        assertFalse(h.isHolder(a));

        // The same account counts on the chain it was made for.
        vm.chainId(block.chainid + 1);
        assertTrue(h.isHolder(a));
    }

    function test_boundAccountFromAnotherRegistry_isNotAHolder() public {
        AgentHolderFeeHook h = _hook(0x5004, _config());
        uint256 id = inft.mint(alice);
        TestERC6551Registry other = new TestERC6551Registry();
        address a = other.createAccount(address(accountImpl), bytes32(0), block.chainid, address(inft), id);
        assertFalse(h.isHolder(a));
    }

    function test_contractOfTheSameSize_isNotAHolder() public {
        AgentHolderFeeHook h = _hook(0x5005, _config());
        uint256 id = inft.mint(alice);
        address real = registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(inft), id);

        // A byte-for-byte copy of a real account's code at another address: right size, right footer, wrong address.
        address copy = makeAddr("copy");
        vm.etch(copy, real.code);
        assertEq(copy.code.length, 0xad);
        assertTrue(h.isHolder(real));
        assertFalse(h.isHolder(copy));
    }

    function test_boundAccountOfATokenNobodyHolds_countsButCannotAct() public {
        // The check proves which token an account is bound to, not that the token exists. Such an account has
        // no holder to act for it, so there is nobody to use the lower fee.
        AgentHolderFeeHook h = _hook(0x5006, _config());
        MockERC6551Account a = MockERC6551Account(
            registry.createAccount(address(accountImpl), bytes32(0), block.chainid, address(inft), 999)
        );
        assertEq(inft.ownerOf(999), address(0));
        assertTrue(h.isHolder(address(a)));

        vm.expectRevert("not holder");
        vm.prank(alice);
        a.execute(address(router), "");
    }

    // ───── the address must carry exactly the hook's flags ─────

    function test_addressWithAnExtraFlag_constructorReverts() public {
        address where = address(uint160(_hookAddress(0x6001)) | uint160(Hooks.BEFORE_INITIALIZE_FLAG));
        (bool ok, bytes memory ret) = _tryDeploy(where, _config());
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, where));
    }

    function test_addressMissingAFlag_constructorReverts() public {
        address where = address(uint160(Hooks.BEFORE_SWAP_FLAG) ^ (uint160(0x6002) << 144));
        (bool ok, bytes memory ret) = _tryDeploy(where, _config());
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, where));
    }
}
