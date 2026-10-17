// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {SpinBridge} from "../src/SpinBridge.sol";
import {ISpinBridge} from "../src/interfaces/ISpinBridge.sol";
import {IXERC20} from "../src/interfaces/IXERC20.sol";
import {SpinBridgeMessage} from "../src/SpinBridgeMessage.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {SpinXERC20Lockbox} from "../src/token/SpinXERC20Lockbox.sol";
import {MockStable, MockFeeOnTransfer, MockCanonical} from "./mocks/MockTokens.sol";
import {Attesters} from "./utils/Attesters.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @dev Two chains (A=1001, B=1002) emulated in one test via vm.chainId. Bridges have different
///      addresses here (no CREATE2 in unit tests) — peers are explicit anyway; the same-address
///      property is proven by the forge script + e2e.
contract SpinBridgeTest is Test {
    using SpinBridgeMessage for SpinBridgeMessage.Message;

    uint256 constant A = 1001;
    uint256 constant B = 1002;
    uint256 constant LIMIT = 1_000e18;
    uint256 constant N = 5;
    uint256 constant T = 3;

    SpinXERC20Factory factory;
    SpinXERC20 tokenA;
    SpinXERC20 tokenB;
    SpinBridge bridgeA;
    SpinBridge bridgeB;
    Attesters att;

    address owner = address(this);
    address guardian = address(0x6A5D);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address seed = address(0x5EED); // a "bridge" with big limits used only to hand out balances

    function setUp() public {
        att = new Attesters(N);
        factory = new SpinXERC20Factory();
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);

        // chain A
        vm.chainId(A);
        tokenA = SpinXERC20(factory.deployXERC20("xSCI", "xSCI", 18, bytes32("t"), owner, none, noneU, noneU));
        bridgeA = new SpinBridge(owner, att.all(), T);
        tokenA.setLimits(address(bridgeA), LIMIT, LIMIT);
        tokenA.setLimits(seed, type(uint256).max / 2, 0);
        bridgeA.setGuardian(guardian);

        // chain B
        vm.chainId(B);
        tokenB = SpinXERC20(factory.deployXERC20("xSCI", "xSCI", 18, bytes32("u"), owner, none, noneU, noneU));
        bridgeB = new SpinBridge(owner, att.all(), T);
        tokenB.setLimits(address(bridgeB), LIMIT, LIMIT);
        bridgeB.setGuardian(guardian);
        bridgeB.setPeer(A, address(bridgeA));
        bridgeB.setRoute(address(tokenB), A, address(tokenA));

        vm.chainId(A);
        bridgeA.setPeer(B, address(bridgeB));
        bridgeA.setRoute(address(tokenA), B, address(tokenB));

        // give alice 500 xSCI on A
        vm.prank(seed);
        tokenA.mint(alice, 500e18);
        vm.prank(alice);
        tokenA.approve(address(bridgeA), type(uint256).max);
    }

    /* ─────────── helpers ─────────── */

    function _msgAB(address sender, address recipient, uint256 net, uint256 nonce)
        internal
        view
        returns (SpinBridgeMessage.Message memory)
    {
        return SpinBridgeMessage.Message({
            srcChainId: A,
            srcBridge: address(bridgeA),
            dstChainId: B,
            dstBridge: address(bridgeB),
            srcToken: address(tokenA),
            dstToken: address(tokenB),
            sender: sender,
            recipient: recipient,
            amount: net,
            nonce: nonce,
            payloadHash: bytes32(0)
        });
    }

    function _sendAB(uint256 amount) internal returns (SpinBridgeMessage.Message memory m, bytes32 opId) {
        vm.chainId(A);
        uint256 nonce = bridgeA.outboundNonce();
        vm.prank(alice);
        opId = bridgeA.send(address(tokenA), amount, B, bob);
        m = _msgAB(alice, bob, amount, nonce);
        assertEq(opId, m.opId());
    }

    function _sigsB(SpinBridgeMessage.Message memory m, uint256[] memory idx)
        internal
        view
        returns (bytes[] memory)
    {
        return att.sign(bridgeB, m, bridgeB.attesterEpoch(), idx);
    }

    /* ─────────── 1-2 happy paths ─────────── */

    function test_happyPath_AtoB() public {
        (SpinBridgeMessage.Message memory m, bytes32 opId) = _sendAB(100e18);
        assertEq(tokenA.balanceOf(alice), 400e18);
        assertEq(tokenA.burningCurrentLimitOf(address(bridgeA)), LIMIT - 100e18);
        assertEq(bridgeA.outboundNonce(), 1);

        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.expectEmit(true, true, true, true);
        emit ISpinBridge.Delivered(opId, A, bob, address(tokenB), 100e18);
        bridgeB.deliver(m, sigs);
        assertEq(tokenB.balanceOf(bob), 100e18);
        assertTrue(bridgeB.delivered(opId));
        assertEq(tokenB.mintingCurrentLimitOf(address(bridgeB)), LIMIT - 100e18);
    }

    function test_roundTrip_BtoA() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(100e18);
        vm.chainId(B);
        bridgeB.deliver(m, _sigsB(m, att.idx3(0, 1, 2)));

        // bob sends 40 back to alice
        vm.startPrank(bob);
        tokenB.approve(address(bridgeB), 40e18);
        uint256 nonce = bridgeB.outboundNonce();
        bytes32 opId = bridgeB.send(address(tokenB), 40e18, A, alice);
        vm.stopPrank();
        SpinBridgeMessage.Message memory back = SpinBridgeMessage.Message({
            srcChainId: B,
            srcBridge: address(bridgeB),
            dstChainId: A,
            dstBridge: address(bridgeA),
            srcToken: address(tokenB),
            dstToken: address(tokenA),
            sender: bob,
            recipient: alice,
            amount: 40e18,
            nonce: nonce,
            payloadHash: bytes32(0)
        });
        assertEq(opId, back.opId());

        vm.chainId(A);
        bytes[] memory sigs = att.sign(bridgeA, back, bridgeA.attesterEpoch(), att.idx3(2, 3, 4));
        bridgeA.deliver(back, sigs);
        assertEq(tokenA.balanceOf(alice), 440e18);
        assertEq(tokenB.balanceOf(bob), 60e18);
    }

    /* ─────────── 3-4 limits ─────────── */

    function test_overMintLimit_reverts() public {
        // raise A's burn limit so a 1001 send is possible, then B's 1000 mint limit blocks it
        tokenA.setLimits(address(bridgeA), LIMIT, 2_000e18);
        vm.prank(seed);
        tokenA.mint(alice, 1_000e18);
        (SpinBridgeMessage.Message memory m,) = _sendAB(1_001e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_overBurnLimit_reverts() public {
        vm.prank(seed);
        tokenA.mint(alice, 1_000e18);
        vm.chainId(A);
        vm.prank(alice);
        vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
        bridgeA.send(address(tokenA), 1_001e18, B, bob);
    }

    /* ─────────── 5-8 destination checks ─────────── */

    function test_wrongDstChain_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(A); // deliver on the wrong chain (A) — chainid mismatch
        bytes[] memory sigs = att.sign(bridgeB, m, bridgeB.attesterEpoch(), att.idx3(0, 1, 2));
        vm.expectRevert(ISpinBridge.WrongDestinationChain.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_wrongDstBridge_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        m.dstBridge = address(0xD00D);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.expectRevert(ISpinBridge.WrongDestinationBridge.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_unknownPeer_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        // (a) peer disabled
        bridgeB.setPeer(A, address(0));
        vm.expectRevert(ISpinBridge.UnknownPeer.selector);
        bridgeB.deliver(m, sigs);
        // (b) peer set to a different bridge than the message claims
        bridgeB.setPeer(A, address(0xBEEF));
        vm.expectRevert(ISpinBridge.UnknownPeer.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_unroutedToken_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        // (a) route missing on B
        bridgeB.setRoute(address(tokenB), A, address(0));
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.expectRevert(ISpinBridge.UnknownRoute.selector);
        bridgeB.deliver(m, sigs);
        // (b) route points at a different src token
        bridgeB.setRoute(address(tokenB), A, address(0xCAFE));
        vm.expectRevert(ISpinBridge.UnknownRoute.selector);
        bridgeB.deliver(m, sigs);
        // (c) message names an unrouted dst token entirely (even signed)
        bridgeB.setRoute(address(tokenB), A, address(tokenA));
        m.dstToken = address(0xCAFE);
        sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.expectRevert(ISpinBridge.UnknownRoute.selector);
        bridgeB.deliver(m, sigs);
    }

    /* ─────────── 9-13 signature verification ─────────── */

    function test_belowThreshold_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx2(0, 1));
        vm.expectRevert(ISpinBridge.InsufficientSignatures.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_duplicateSigner_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory two = _sigsB(m, att.idx2(0, 1));
        bytes[] memory sigs = new bytes[](3);
        sigs[0] = two[0];
        sigs[1] = two[0]; // same signature twice → not strictly ascending
        sigs[2] = two[1];
        vm.expectRevert(ISpinBridge.SignersNotAscending.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_unsortedSigners_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sorted = _sigsB(m, att.idx3(0, 1, 2));
        bytes[] memory sigs = new bytes[](3);
        sigs[0] = sorted[2];
        sigs[1] = sorted[1];
        sigs[2] = sorted[0];
        vm.expectRevert(ISpinBridge.SignersNotAscending.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_nonAttesterSigner_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes32 digest = bridgeB.hashMessage(m, bridgeB.attesterEpoch());
        // two real attesters + one outsider (key 99), all sorted by address
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(99, digest);
        address outsider = vm.addr(99);
        bytes[] memory two = _sigsB(m, att.idx2(0, 1));
        // build a correctly ordered array
        address a0 = att.addrOf(0) < att.addrOf(1) ? att.addrOf(0) : att.addrOf(1);
        address a1 = att.addrOf(0) < att.addrOf(1) ? att.addrOf(1) : att.addrOf(0);
        bytes[] memory sigs = new bytes[](3);
        bytes memory os = abi.encodePacked(r, s, v);
        if (outsider < a0) {
            sigs[0] = os;
            sigs[1] = two[0];
            sigs[2] = two[1];
        } else if (outsider < a1) {
            sigs[0] = two[0];
            sigs[1] = os;
            sigs[2] = two[1];
        } else {
            sigs[0] = two[0];
            sigs[1] = two[1];
            sigs[2] = os;
        }
        vm.expectRevert(abi.encodeWithSelector(ISpinBridge.NotAttester.selector, outsider));
        bridgeB.deliver(m, sigs);
    }

    function test_badSignatureBytes_and_malleatedS_revert() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        // (a) garbage length
        bytes[] memory bad = new bytes[](3);
        bad[0] = hex"deadbeef";
        bad[1] = sigs[1];
        bad[2] = sigs[2];
        vm.expectRevert(ISpinBridge.InvalidSignature.selector);
        bridgeB.deliver(m, bad);
        // (b) high-s malleation of a valid signature: s' = n - s, v' = 27+28-v
        (bytes32 r, bytes32 s, uint8 v) = _split(sigs[0]);
        uint256 nOrder = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
        bytes32 s2 = bytes32(nOrder - uint256(s));
        uint8 v2 = v == 27 ? 28 : 27;
        bad[0] = abi.encodePacked(r, s2, v2);
        vm.expectRevert(ISpinBridge.InvalidSignature.selector);
        bridgeB.deliver(m, bad);
        // (c) signature over the SOURCE chain's domain (A) is not valid on B → recovers a non-attester
        vm.chainId(A);
        bytes[] memory wrongDomain = att.sign(bridgeA, m, bridgeB.attesterEpoch(), att.idx3(0, 1, 2));
        vm.chainId(B);
        vm.expectRevert(); // NotAttester(<random>) or SignersNotAscending depending on recovered order
        bridgeB.deliver(m, wrongDomain);
    }

    function _split(bytes memory sig) internal pure returns (bytes32 r, bytes32 s, uint8 v) {
        assembly {
            r := mload(add(sig, 32))
            s := mload(add(sig, 64))
            v := byte(0, mload(add(sig, 96)))
        }
    }

    /* ─────────── 14-16 replay / pause / epoch ─────────── */

    function test_replay_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        bridgeB.deliver(m, sigs);
        vm.expectRevert(ISpinBridge.AlreadyDelivered.selector);
        bridgeB.deliver(m, sigs);
    }

    function test_pause_blocksBothPaths_guardianCanPauseNotUnpause() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.prank(guardian);
        bridgeB.pause();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        bridgeB.deliver(m, sigs);
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, guardian));
        bridgeB.unpause();
        bridgeB.unpause(); // owner
        bridgeB.deliver(m, sigs);
        assertEq(tokenB.balanceOf(bob), 1e18);

        vm.chainId(A);
        vm.prank(alice);
        vm.expectRevert(ISpinBridge.NotGuardian.selector);
        bridgeA.pause();
        bridgeA.pause(); // owner
        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        bridgeA.send(address(tokenA), 1e18, B, bob);
    }

    function test_epochBump_invalidatesOldSigs_sameOpIdReattested() public {
        (SpinBridgeMessage.Message memory m, bytes32 opId) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory old = _sigsB(m, att.idx3(0, 1, 2));
        assertEq(bridgeB.attesterEpoch(), 1);
        // rotate: drop attester 0, keep 1..4, threshold 2
        address[] memory newSet = new address[](4);
        for (uint256 i = 0; i < 4; i++) {
            newSet[i] = att.addrOf(i + 1);
        }
        bridgeB.setAttesters(newSet, 2);
        assertEq(bridgeB.attesterEpoch(), 2);
        assertFalse(bridgeB.isAttester(att.addrOf(0)));
        vm.expectRevert(); // old sigs recover to non-attesters under the new digest
        bridgeB.deliver(m, old);
        // re-attest by the new set — same opId
        bytes[] memory fresh = _sigsB(m, att.idx2(3, 4));
        bridgeB.deliver(m, fresh);
        assertTrue(bridgeB.delivered(opId));
    }

    /* ─────────── 17-19 no fee, payload, allowance / zero inputs ─────────── */

    /// SPINBRIDGE takes no fee: the whole amount is burned, carried and minted. (BANKON PHI is charged in the
    /// native coin by the SPINTRADE route that starts a transfer, never out of the bridged amount.)
    function test_noFee_amountArrivesWhole() public {
        vm.chainId(A);
        uint256 nonce = bridgeA.outboundNonce();
        vm.prank(alice);
        bytes32 opId = bridgeA.send(address(tokenA), 100e18, B, bob);
        assertEq(tokenA.balanceOf(alice), 400e18);
        SpinBridgeMessage.Message memory m = _msgAB(alice, bob, 100e18, nonce);
        assertEq(opId, m.opId());
        vm.chainId(B);
        bridgeB.deliver(m, _sigsB(m, att.idx3(0, 1, 2)));
        assertEq(tokenB.balanceOf(bob), 100e18);
    }

    /// A payload hash rides in the signed message to the recipient (an arrival contract); signatures over one
    /// payload do not deliver another, and the bridge itself does nothing with it.
    function test_sendWithPayload_hashIsSignedAndCarried() public {
        bytes32 order = keccak256("swap 100 xSCI for at least 99 USDC, to bob, before t");
        vm.chainId(A);
        uint256 nonce = bridgeA.outboundNonce();
        vm.prank(alice);
        bytes32 opId = bridgeA.sendWithPayload(address(tokenA), 100e18, B, bob, order);
        SpinBridgeMessage.Message memory m = _msgAB(alice, bob, 100e18, nonce);
        m.payloadHash = order;
        assertEq(opId, m.opId(), "the opId does not depend on the payload");

        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        SpinBridgeMessage.Message memory swapped = _msgAB(alice, bob, 100e18, nonce); // a copy, not an alias
        swapped.payloadHash = keccak256("another order");
        vm.expectRevert(); // recovered signers are not the attesters
        bridgeB.deliver(swapped, sigs);
        bridgeB.deliver(m, sigs);
        assertEq(tokenB.balanceOf(bob), 100e18);
    }

    function test_send_requiresAllowance() public {
        vm.chainId(A);
        vm.prank(alice);
        tokenA.approve(address(bridgeA), 0);
        vm.prank(alice);
        vm.expectRevert();
        bridgeA.send(address(tokenA), 1e18, B, bob);
    }

    function test_send_zeroInputs_revert() public {
        vm.chainId(A);
        vm.startPrank(alice);
        vm.expectRevert(ISpinBridge.ZeroAmount.selector);
        bridgeA.send(address(tokenA), 0, B, bob);
        vm.expectRevert(ISpinBridge.ZeroAddress.selector);
        bridgeA.send(address(tokenA), 1e18, B, address(0));
        vm.expectRevert(ISpinBridge.UnknownPeer.selector);
        bridgeA.send(address(tokenA), 1e18, 4242, bob);
        vm.expectRevert(ISpinBridge.UnknownRoute.selector);
        bridgeA.send(address(0xCAFE), 1e18, B, bob);
        vm.stopPrank();
    }

    /* ─────────── 20-22 permissionless deliver / governance ─────────── */

    function test_deliver_isPermissionless() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory sigs = _sigsB(m, att.idx3(0, 1, 2));
        vm.prank(address(0x1234567));
        bridgeB.deliver(m, sigs);
        assertEq(tokenB.balanceOf(bob), 1e18);
    }

    function test_ownerOnlySetters_andAttesterBounds() public {
        vm.chainId(B);
        address[] memory set = att.all();
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        bridgeB.setAttesters(set, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        bridgeB.setPeer(A, address(1));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        bridgeB.setRoute(address(tokenB), A, address(1));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        bridgeB.setLockbox(address(tokenB), address(0));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        bridgeB.setGuardian(alice);
        vm.stopPrank();

        // bounds
        vm.expectRevert(ISpinBridge.InvalidThreshold.selector);
        bridgeB.setAttesters(set, 0);
        vm.expectRevert(ISpinBridge.InvalidThreshold.selector);
        bridgeB.setAttesters(set, N + 1);
        address[] memory empty = new address[](0);
        vm.expectRevert(ISpinBridge.InvalidThreshold.selector);
        bridgeB.setAttesters(empty, 1);
        address[] memory dup = new address[](2);
        dup[0] = att.addrOf(0);
        dup[1] = att.addrOf(0);
        vm.expectRevert(ISpinBridge.DuplicateAttester.selector);
        bridgeB.setAttesters(dup, 1);
        address[] memory zero = new address[](1);
        vm.expectRevert(ISpinBridge.ZeroAddress.selector);
        bridgeB.setAttesters(zero, 1);
        address[] memory big = new address[](33);
        for (uint256 i = 0; i < 33; i++) {
            big[i] = address(uint160(i + 1));
        }
        vm.expectRevert(ISpinBridge.TooManyAttesters.selector);
        bridgeB.setAttesters(big, 1);
        vm.expectRevert(ISpinBridge.SelfPeer.selector);
        bridgeB.setPeer(B, address(1));
        MockStable base = new MockStable("Base", "BASE", 18);
        address lbB = factory.deployLockbox(address(tokenB), address(base), bytes32("lbB"));
        vm.expectRevert(ISpinBridge.LockboxMismatch.selector);
        bridgeB.setLockbox(address(tokenA), lbB); // lockbox wraps tokenB, not tokenA
        bridgeB.setLockbox(address(tokenB), lbB);
        assertEq(bridgeB.lockboxOf(address(tokenB)), lbB);
    }

    function test_ownable2Step_handoff() public {
        vm.chainId(B);
        address overseer = address(0x0BE5EE);
        bridgeB.transferOwnership(overseer);
        assertEq(bridgeB.owner(), owner); // not yet
        vm.prank(overseer);
        bridgeB.acceptOwnership();
        assertEq(bridgeB.owner(), overseer);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        bridgeB.setGuardian(address(0));
        vm.prank(overseer);
        bridgeB.setGuardian(address(0));
        assertEq(bridgeB.guardian(), address(0));
    }

    /* ─────────── 23 sendCanonical ─────────── */

    function test_sendCanonical_lockAndBurnInOneTx() public {
        vm.chainId(A);
        MockCanonical canon = new MockCanonical(alice);
        address lockbox = factory.deployLockbox(address(tokenA), address(canon), bytes32("lb"));
        bridgeA.setLockbox(address(tokenA), lockbox);
        assertEq(bridgeA.lockboxOf(address(tokenA)), lockbox);

        vm.startPrank(alice);
        canon.approve(address(bridgeA), 100e18);
        uint256 nonce = bridgeA.outboundNonce();
        bytes32 opId = bridgeA.sendCanonical(address(tokenA), 100e18, B, bob);
        vm.stopPrank();

        assertEq(canon.balanceOf(lockbox), 100e18); // locked
        assertEq(tokenA.balanceOf(address(bridgeA)), 0); // minted-then-burned, nothing stranded
        assertEq(canon.allowance(address(bridgeA), lockbox), 0); // no standing approval
        SpinBridgeMessage.Message memory m = _msgAB(alice, bob, 100e18, nonce);
        assertEq(opId, m.opId());

        vm.chainId(B);
        bridgeB.deliver(m, _sigsB(m, att.idx3(0, 1, 2)));
        assertEq(tokenB.balanceOf(bob), 100e18);

        // unregistered xToken
        vm.chainId(A);
        vm.expectRevert(ISpinBridge.NoLockbox.selector);
        bridgeA.sendCanonical(address(tokenB), 1, B, bob);
    }

    function test_sendCanonical_feeOnTransferCanonical_creditsDelta() public {
        vm.chainId(A);
        MockFeeOnTransfer fot = new MockFeeOnTransfer(100); // 1% burn per transfer
        fot.mint(alice, 1_000e18);
        address lockbox = factory.deployLockbox(address(tokenA), address(fot), bytes32("lb"));
        bridgeA.setLockbox(address(tokenA), lockbox);

        vm.startPrank(alice);
        fot.approve(address(bridgeA), 100e18);
        uint256 nonce = bridgeA.outboundNonce();
        bridgeA.sendCanonical(address(tokenA), 100e18, B, bob);
        vm.stopPrank();
        // alice→bridge loses 1% (99 arrive), bridge→lockbox loses another 1% (98.01 locked);
        // the lockbox mints exactly what IT received, and the bridge burns exactly what IT was minted.
        uint256 locked = fot.balanceOf(lockbox);
        assertEq(locked, 98.01e18);
        assertEq(tokenA.balanceOf(address(bridgeA)), 0);
        SpinBridgeMessage.Message memory m = _msgAB(alice, bob, locked, nonce);
        vm.chainId(B);
        bridgeB.deliver(m, _sigsB(m, att.idx3(0, 1, 2)));
        assertEq(tokenB.balanceOf(bob), locked); // backed 1:1 by what is actually locked
    }

    /* ─────────── 24-25 digest vector / TooManySignatures ─────────── */

    /// @dev Fixed vector shared with relayer/selftest.mjs. Proves (a) the hand-rolled EIP-712 formula
    ///      matches OZ's `_hashTypedDataV4` for the live bridge, and (b) pins the vector value.
    function test_digestVector_matchesRelayer() public {
        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: 31337,
            srcBridge: 0x1111111111111111111111111111111111111111,
            dstChainId: 31338,
            dstBridge: 0x1111111111111111111111111111111111111111,
            srcToken: 0x2222222222222222222222222222222222222222,
            dstToken: 0x2222222222222222222222222222222222222222,
            sender: 0x3333333333333333333333333333333333333333,
            recipient: 0x4444444444444444444444444444444444444444,
            amount: 1e18,
            nonce: 7,
            payloadHash: bytes32(0)
        });
        // (a) formula == OZ on the live bridge (domain of bridgeB on chain B)
        vm.chainId(B);
        bytes32 live = bridgeB.hashMessage(m, 1);
        assertEq(live, _digest(m, 1, B, address(bridgeB)));
        // (b) pinned vector under the canonical (31338, 0x1111…) domain
        bytes32 vec = _digest(m, 1, 31338, 0x1111111111111111111111111111111111111111);
        console2.logBytes32(vec);
        assertEq(
            SpinBridgeMessage.MESSAGE_TYPEHASH,
            0x1d5ba03daf8c8d9306f9294e98bc318852719dff128c7f889c157f979554f2f1,
            "typehash"
        );
        assertEq(vec, 0x6e54fe52663e882bb9940e886e50f81452d12ea0bff3e09521fc46ccc2f427df, "digest vector");
        // (c) with a payload (a swap-on-arrival order): relayer/selftest.mjs pins the same value
        m.payloadHash = 0xabababababababababababababababababababababababababababababababab;
        assertEq(
            _digest(m, 1, 31338, 0x1111111111111111111111111111111111111111),
            0x281354ed7e1c3c361c2ca18b2db5e6e39fdefbce6301f2a3558eb9fe95e0e14b,
            "digest vector with a payload"
        );
        m.payloadHash = bytes32(0);
        assertEq(
            m.opId(),
            keccak256(abi.encode(uint256(31337), 0x1111111111111111111111111111111111111111, uint256(7)))
        );
    }

    function _digest(SpinBridgeMessage.Message memory m, uint64 epoch, uint256 chainId, address bridge)
        internal
        pure
        returns (bytes32)
    {
        bytes32 ds = keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256("SpinBridge"),
                keccak256("1"),
                chainId,
                bridge
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", ds, m.structHash(epoch)));
    }

    function test_tooManySignatures_reverts() public {
        (SpinBridgeMessage.Message memory m,) = _sendAB(1e18);
        vm.chainId(B);
        bytes[] memory five = _sigsB(m, att.idxRange(0, 5));
        bytes[] memory six = new bytes[](6);
        for (uint256 i = 0; i < 5; i++) {
            six[i] = five[i];
        }
        six[5] = five[4];
        vm.expectRevert(ISpinBridge.TooManySignatures.selector);
        bridgeB.deliver(m, six);
        // exactly n is fine
        bridgeB.deliver(m, five);
    }
}
