// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SpinBridge} from "../src/SpinBridge.sol";
import {ISpinBridge} from "../src/interfaces/ISpinBridge.sol";
import {IXERC20} from "../src/interfaces/IXERC20.sol";
import {SpinBridgeMessage} from "../src/SpinBridgeMessage.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {Attesters} from "./utils/Attesters.sol";

/// @dev Property tests over the two things that must never be wrong: quorum verification and the
///      amount/limit/fee arithmetic.
contract SpinBridgeFuzzTest is Test {
    using SpinBridgeMessage for SpinBridgeMessage.Message;

    uint256 constant A = 1001;
    uint256 constant B = 1002;
    uint256 constant MAXN = 8;

    SpinXERC20Factory factory;
    SpinXERC20 tokenA;
    SpinXERC20 tokenB;
    Attesters att;
    address collector = address(0xFEE);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address seed = address(0x5EED);

    function setUp() public {
        att = new Attesters(MAXN);
        factory = new SpinXERC20Factory();
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        vm.chainId(A);
        tokenA = SpinXERC20(
            factory.deployXERC20("xSCI", "xSCI", 18, bytes32("t"), address(this), none, noneU, noneU)
        );
        tokenA.setLimits(seed, type(uint256).max / 2, 0);
        vm.chainId(B);
        tokenB = SpinXERC20(
            factory.deployXERC20("xSCI", "xSCI", 18, bytes32("u"), address(this), none, noneU, noneU)
        );
    }

    function _pair(uint256 n, uint256 t, uint256 limitA, uint256 limitB)
        internal
        returns (SpinBridge bridgeA, SpinBridge bridgeB)
    {
        address[] memory set = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            set[i] = att.addrOf(i);
        }
        vm.chainId(A);
        bridgeA = new SpinBridge(address(this), collector, set, t);
        tokenA.setLimits(address(bridgeA), limitA, limitA);
        vm.chainId(B);
        bridgeB = new SpinBridge(address(this), collector, set, t);
        tokenB.setLimits(address(bridgeB), limitB, limitB);
        bridgeB.setPeer(A, address(bridgeA));
        bridgeB.setRoute(address(tokenB), A, address(tokenA));
        vm.chainId(A);
        bridgeA.setPeer(B, address(bridgeB));
        bridgeA.setRoute(address(tokenA), B, address(tokenB));
    }

    /// @notice A signature subset delivers IFF it contains ≥ threshold DISTINCT attesters (sorted).
    function testFuzz_quorum(uint8 nRaw, uint8 tRaw, uint8 maskRaw) public {
        uint256 n = bound(nRaw, 1, MAXN);
        uint256 t = bound(tRaw, 1, n);
        uint256 mask = uint256(maskRaw) & ((1 << n) - 1); // subset of the n attesters
        (SpinBridge bridgeA, SpinBridge bridgeB) = _pair(n, t, 1e24, 1e24);

        vm.chainId(A);
        vm.prank(seed);
        tokenA.mint(alice, 1e18);
        vm.startPrank(alice);
        tokenA.approve(address(bridgeA), 1e18);
        bridgeA.send(address(tokenA), 1e18, B, bob);
        vm.stopPrank();
        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: A,
            srcBridge: address(bridgeA),
            dstChainId: B,
            dstBridge: address(bridgeB),
            srcToken: address(tokenA),
            dstToken: address(tokenB),
            sender: alice,
            recipient: bob,
            amount: 1e18,
            nonce: 0
        });

        // build the subset
        uint256 k;
        for (uint256 i = 0; i < n; i++) {
            if (mask & (1 << i) != 0) k++;
        }
        uint256[] memory idx = new uint256[](k);
        uint256 j;
        for (uint256 i = 0; i < n; i++) {
            if (mask & (1 << i) != 0) idx[j++] = i;
        }

        vm.chainId(B);
        bytes[] memory sigs = att.sign(bridgeB, m, bridgeB.attesterEpoch(), idx);
        if (k >= t) {
            bridgeB.deliver(m, sigs);
            assertEq(tokenB.balanceOf(bob), 1e18);
            assertTrue(bridgeB.delivered(m.opId()));
        } else {
            vm.expectRevert(ISpinBridge.InsufficientSignatures.selector);
            bridgeB.deliver(m, sigs);
            assertEq(tokenB.balanceOf(bob), 0);
        }
    }

    /// @notice Fee/limit arithmetic: burn consumes exactly `amount - fee` of the burn limit, the
    ///         collector receives exactly `fee`, the message carries `amount - fee`, and the mint on
    ///         B succeeds iff `amount - fee` ≤ B's mint limit.
    function testFuzz_amountsFeesLimits(uint96 amountRaw, uint16 feeRaw, uint96 limitBRaw) public {
        uint256 amount = bound(amountRaw, 1, 1e27);
        uint16 fee = uint16(bound(feeRaw, 0, 34));
        uint256 limitB = bound(limitBRaw, 1, 1e27);
        (SpinBridge bridgeA, SpinBridge bridgeB) = _pair(3, 2, 1e27, limitB);

        vm.chainId(A);
        bridgeA.setFeeBps(fee);
        vm.prank(seed);
        tokenA.mint(alice, amount);
        vm.startPrank(alice);
        tokenA.approve(address(bridgeA), amount);
        uint256 expectedFee = (amount * fee) / 10_000;
        uint256 net = amount - expectedFee;
        // fee ≤ 34 bps ⇒ fee < amount for every amount ≥ 1, so net ≥ 1 always (no ZeroAmount path).
        assertGt(net, 0);
        bridgeA.send(address(tokenA), amount, B, bob);
        vm.stopPrank();
        assertEq(tokenA.balanceOf(collector), expectedFee);
        assertEq(tokenA.balanceOf(alice), 0);
        assertEq(tokenA.burningCurrentLimitOf(address(bridgeA)), 1e27 - net);

        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: A,
            srcBridge: address(bridgeA),
            dstChainId: B,
            dstBridge: address(bridgeB),
            srcToken: address(tokenA),
            dstToken: address(tokenB),
            sender: alice,
            recipient: bob,
            amount: net,
            nonce: 0
        });
        vm.chainId(B);
        bytes[] memory sigs = att.sign(bridgeB, m, bridgeB.attesterEpoch(), att.idx2(0, 2));
        if (net <= limitB) {
            bridgeB.deliver(m, sigs);
            assertEq(tokenB.balanceOf(bob), net);
            assertEq(tokenB.mintingCurrentLimitOf(address(bridgeB)), limitB - net);
        } else {
            vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
            bridgeB.deliver(m, sigs);
        }
    }

    /// @notice opIds are unique across nonces and across source bridges/chains.
    function testFuzz_opIdUnique(uint256 n1, uint256 n2, uint256 c1, uint256 c2, address b1, address b2)
        public
        pure
    {
        vm.assume(n1 != n2 || c1 != c2 || b1 != b2);
        assertTrue(SpinBridgeMessage.opIdOf(c1, b1, n1) != SpinBridgeMessage.opIdOf(c2, b2, n2));
    }
}
