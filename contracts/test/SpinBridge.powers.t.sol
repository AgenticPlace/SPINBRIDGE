// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {SpinBridge} from "../src/SpinBridge.sol";
import {ISpinBridge} from "../src/interfaces/ISpinBridge.sol";
import {IXERC20} from "../src/interfaces/IXERC20.sol";
import {SpinBridgeMessage} from "../src/SpinBridgeMessage.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {MockStable} from "./mocks/MockTokens.sol";
import {Attesters} from "./utils/Attesters.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @notice The owner cannot be made to compromise the bridge for ever: each power that could mint or
///         misroute value can be given up one way, and what only stops or narrows the bridge stays.
///         Also the heaviest delivery (32 of 32 signatures), measured.
contract SpinBridgePowersTest is Test {
    using SpinBridgeMessage for SpinBridgeMessage.Message;

    uint256 constant A = 1001;
    uint256 constant B = 1002;
    uint256 constant LIMIT = 1_000e18;

    SpinXERC20Factory factory;
    SpinXERC20 token;
    SpinBridge bridge;
    Attesters att;
    address guardian = address(0x6A5D);
    address peerA = address(0xAAAA);
    address tokenA = address(0xBBBB);

    function setUp() public {
        att = new Attesters(5);
        factory = new SpinXERC20Factory();
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        vm.chainId(B);
        token = SpinXERC20(
            factory.deployXERC20("xSCI", "xSCI", 18, bytes32("t"), address(this), none, noneU, noneU)
        );
        bridge = new SpinBridge(address(this), att.all(), 3);
        token.setLimits(address(bridge), LIMIT, LIMIT);
        bridge.setGuardian(guardian);
        bridge.setPeer(A, peerA);
        bridge.setRoute(address(token), A, tokenA);
    }

    function test_renounce_onlyOwner_knownBitsOnly_oneWay() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        bridge.renounce(1);
        vm.expectRevert(ISpinBridge.UnknownPower.selector);
        bridge.renounce(0);
        vm.expectRevert(ISpinBridge.UnknownPower.selector);
        bridge.renounce(32);
        assertEq(bridge.ALL_POWERS(), 31);

        bridge.renounce(bridge.POWER_PEERS());
        assertEq(bridge.renounced(), 2);
        bridge.renounce(bridge.POWER_PEERS() | bridge.POWER_ROUTES());
        assertEq(bridge.renounced(), 6, "bits are only added");
    }

    function test_attesters_renounced_setCanNeverChange() public {
        bridge.renounce(bridge.POWER_ATTESTERS());
        address[] memory set = att.all();
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setAttesters(set, 1);
        assertEq(bridge.threshold(), 3);
        assertEq(bridge.attesterEpoch(), 1);
    }

    function test_peers_routes_lockboxes_renounced_closingStillWorks() public {
        MockStable base = new MockStable("Base", "BASE", 18);
        address lb = factory.deployLockbox(address(token), address(base), bytes32("lb"));
        bridge.setLockbox(address(token), lb);
        bridge.renounce(bridge.POWER_PEERS() | bridge.POWER_ROUTES() | bridge.POWER_LOCKBOXES());

        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setPeer(1003, address(0xC0FFEE)); // a new leg
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setPeer(A, address(0xC0FFEE)); // or repointing an old one
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setRoute(address(token), A, address(0xC0FFEE));
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setLockbox(address(token), lb);

        // what only narrows the bridge stays with the owner
        bridge.setRoute(address(token), A, address(0));
        assertEq(bridge.routes(address(token), A), address(0));
        bridge.setPeer(A, address(0));
        assertEq(bridge.peers(A), address(0));
        bridge.setLockbox(address(token), address(0));
        assertEq(bridge.lockboxOf(address(token)), address(0));
        // and a closed leg stays closed
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setPeer(A, peerA);
    }

    function test_guardian_renounced_staysAndCanStillPause() public {
        bridge.renounce(bridge.POWER_GUARDIAN());
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setGuardian(address(0));
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setGuardian(address(0xBAD));
        vm.prank(guardian);
        bridge.pause();
        assertTrue(bridge.paused());
        bridge.unpause(); // the owner keeps the restart
    }

    function test_renounceOwnership_takesEveryPower() public {
        bridge.renounceOwnership();
        assertEq(bridge.owner(), address(0));
        assertEq(bridge.renounced(), 31);
    }

    function test_powersSurviveAHandoff() public {
        bridge.renounce(bridge.POWER_ATTESTERS());
        address next = address(0x0BE5EE);
        bridge.transferOwnership(next);
        vm.startPrank(next);
        bridge.acceptOwnership();
        address[] memory set = att.all();
        vm.expectRevert(ISpinBridge.PowerRenounced.selector);
        bridge.setAttesters(set, 1);
        vm.stopPrank();
    }

    /* ─────────── the token: raising limits can be given up, lowering never ─────────── */

    function test_token_limitRaisesRenounced_lowerOnly() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        token.renounceLimitRaises();

        token.renounceLimitRaises();
        assertTrue(token.limitRaisesRenounced());
        vm.expectRevert(IXERC20.IXERC20_LimitRaisesRenounced.selector);
        token.setLimits(address(bridge), LIMIT + 1, LIMIT);
        vm.expectRevert(IXERC20.IXERC20_LimitRaisesRenounced.selector);
        token.setLimits(address(bridge), LIMIT, LIMIT + 1);
        vm.expectRevert(IXERC20.IXERC20_LimitRaisesRenounced.selector);
        token.setLimits(address(0xBAD), 1, 0); // a new bridge is a raise from zero

        token.setLimits(address(bridge), LIMIT, LIMIT); // unchanged is allowed
        token.setLimits(address(bridge), LIMIT / 2, LIMIT / 4);
        assertEq(token.mintingMaxLimitOf(address(bridge)), LIMIT / 2);
        vm.expectRevert(IXERC20.IXERC20_LimitRaisesRenounced.selector);
        token.setLimits(address(bridge), LIMIT, LIMIT / 4); // and what was lowered stays lowered
        token.setLimits(address(bridge), 0, 0); // cut the bridge off
        assertEq(token.mintingCurrentLimitOf(address(bridge)), 0);
    }

    function testFuzz_token_afterRenounce_noLimitEverRises(uint256 m0, uint256 b0, uint256 m1, uint256 b1)
        public
    {
        m0 = bound(m0, 0, type(uint256).max / 2);
        b0 = bound(b0, 0, type(uint256).max / 2);
        m1 = bound(m1, 0, type(uint256).max / 2);
        b1 = bound(b1, 0, type(uint256).max / 2);
        address br = address(0xB12D);
        token.setLimits(br, m0, b0);
        token.renounceLimitRaises();
        if (m1 > m0 || b1 > b0) {
            vm.expectRevert(IXERC20.IXERC20_LimitRaisesRenounced.selector);
            token.setLimits(br, m1, b1);
            assertEq(token.mintingMaxLimitOf(br), m0);
            assertEq(token.burningMaxLimitOf(br), b0);
        } else {
            token.setLimits(br, m1, b1);
            assertLe(token.mintingMaxLimitOf(br), m0);
            assertLe(token.burningMaxLimitOf(br), b0);
        }
    }

    /* ─────────── the heaviest delivery ─────────── */

    /// @dev 32 attesters, all 32 signatures, a recipient that has never held the token, the bridge's first use
    ///      of its limit. docs/SECURITY.md quotes this figure; a relayer's gas limit is never set below it.
    function test_gas_heaviestDelivery_32of32() public {
        Attesters big = new Attesters(32);
        bridge.setAttesters(big.all(), 32);
        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: A,
            srcBridge: peerA,
            dstChainId: B,
            dstBridge: address(bridge),
            srcToken: tokenA,
            dstToken: address(token),
            sender: address(0xA11CE),
            recipient: address(0xF4E5),
            amount: 7e18,
            nonce: 0,
            payloadHash: keccak256("an order")
        });
        uint256[] memory idx = new uint256[](32);
        for (uint256 i = 0; i < 32; i++) {
            idx[i] = i;
        }
        bytes[] memory sigs = big.sign(bridge, m, bridge.attesterEpoch(), idx);
        uint256 g = gasleft();
        bridge.deliver(m, sigs);
        uint256 used = g - gasleft();
        console2.log("deliver, 32 of 32 signatures, execution gas:", used);
        assertEq(token.balanceOf(address(0xF4E5)), 7e18);
        assertLt(used, 400_000, "the heaviest delivery outgrew the documented bound");
    }
}
