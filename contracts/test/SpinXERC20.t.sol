// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Lockbox} from "../src/token/SpinXERC20Lockbox.sol";
import {IXERC20} from "../src/interfaces/IXERC20.sol";
import {MockStable, MockWar} from "./mocks/MockTokens.sol";

contract SpinXERC20Test is Test {
    SpinXERC20Factory factory;
    SpinXERC20 token;
    address owner = address(0x0E1);
    address bridgeA = address(0xB41D6E);
    address alice = address(0xA11CE);

    uint256 constant DAY = 1 days;

    function setUp() public {
        factory = new SpinXERC20Factory();
        address[] memory bridges = new address[](1);
        uint256[] memory mints = new uint256[](1);
        uint256[] memory burns = new uint256[](1);
        bridges[0] = bridgeA;
        mints[0] = 1_000e18;
        burns[0] = 1_000e18;
        token = SpinXERC20(
            factory.deployXERC20("SPIN USD", "USDs", 18, bytes32("salt1"), owner, bridges, mints, burns)
        );
    }

    function _deployLockbox(MockStable usdc) internal returns (address lockbox) {
        vm.prank(owner);
        lockbox = factory.deployLockbox(address(token), address(usdc), bytes32("lb"));
    }

    /* ─────────── deterministic address ─────────── */

    function testFactoryPredictsDeployedAddress() public {
        address predicted =
            factory.computeXERC20Address(address(this), "SPIN EUR", "EURs", 18, bytes32("salt2"));
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        address deployed =
            factory.deployXERC20("SPIN EUR", "EURs", 18, bytes32("salt2"), owner, none, noneU, noneU);
        assertEq(deployed, predicted);
    }

    function testSameSaltSameParamsWouldCollide() public {
        // Re-deploying the identical (deployer, salt, symbol) must revert (CREATE2 collision),
        // which is exactly what guarantees one address per (deployer, salt, symbol).
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        vm.expectRevert();
        factory.deployXERC20("SPIN USD", "USDs", 18, bytes32("salt1"), owner, none, noneU, noneU);
    }

    function testSaltIsBoundToDeployer_frontRunIsolation() public {
        // A different deployer with the SAME salt+params lands at a DIFFERENT address, so nobody
        // can pre-claim our token address on an undeployed chain with themselves as owner.
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        address ours = factory.computeXERC20Address(address(this), "SPIN USD", "USDs", 18, bytes32("salt1"));
        address theirs =
            factory.computeXERC20Address(address(0xBAD), "SPIN USD", "USDs", 18, bytes32("salt1"));
        assertEq(ours, address(token));
        assertTrue(theirs != ours);
        vm.prank(address(0xBAD));
        address deployedByThem =
            factory.deployXERC20("SPIN USD", "USDs", 18, bytes32("salt1"), address(0xBAD), none, noneU, noneU);
        assertEq(deployedByThem, theirs);
        assertEq(token.owner(), owner); // ours untouched
    }

    /* ─────────── per-bridge rate limits ─────────── */

    function testBridgeMintsWithinLimit() public {
        vm.prank(bridgeA);
        token.mint(alice, 400e18);
        assertEq(token.balanceOf(alice), 400e18);
        assertEq(token.mintingCurrentLimitOf(bridgeA), 600e18);
    }

    function testBridgeCannotExceedMintLimit() public {
        vm.prank(bridgeA);
        vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
        token.mint(alice, 1_001e18);
    }

    function testUnknownBridgeHasZeroLimit() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
        token.mint(alice, 1);
    }

    function testLimitRefillsLinearlyOverOneDay() public {
        vm.prank(bridgeA);
        token.mint(alice, 1_000e18); // fully consume
        assertEq(token.mintingCurrentLimitOf(bridgeA), 0);

        vm.warp(block.timestamp + DAY / 2); // half a day
        assertApproxEqAbs(token.mintingCurrentLimitOf(bridgeA), 500e18, 1e18);

        vm.warp(block.timestamp + DAY); // well past full duration
        assertEq(token.mintingCurrentLimitOf(bridgeA), 1_000e18);
    }

    function testBurnConsumesBurnLimit() public {
        vm.prank(bridgeA);
        token.mint(alice, 500e18);
        vm.prank(alice);
        token.approve(bridgeA, 500e18);
        vm.prank(bridgeA);
        token.burn(alice, 500e18);
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.burningCurrentLimitOf(bridgeA), 500e18);
    }

    function testBurnRequiresAllowanceWhenCallerIsNotUser() public {
        vm.prank(bridgeA);
        token.mint(alice, 500e18);
        vm.prank(bridgeA);
        vm.expectRevert(); // ERC20InsufficientAllowance
        token.burn(alice, 1);
    }

    function testOnlyOwnerSetsLimits() public {
        vm.prank(address(0xBAD));
        vm.expectRevert();
        token.setLimits(bridgeA, 5_000e18, 5_000e18);

        vm.prank(owner);
        token.setLimits(bridgeA, 5_000e18, 5_000e18);
        assertEq(token.mintingMaxLimitOf(bridgeA), 5_000e18);
    }

    function testLimitsTooHighReverts() public {
        vm.prank(owner);
        vm.expectRevert(IXERC20.IXERC20_LimitsTooHigh.selector);
        token.setLimits(bridgeA, type(uint256).max, 0);
    }

    /* ─────────── lockbox: 1:1 wrap, no rate limit ─────────── */

    function testLockboxWrapsAndBypassesLimits() public {
        MockStable usdc = new MockStable("USD Coin", "USDC", 18);
        address lockbox = _deployLockbox(usdc);
        assertEq(factory.computeLockboxAddress(address(token), address(usdc), bytes32("lb")), lockbox);

        usdc.mint(alice, 10_000e18);
        vm.startPrank(alice);
        usdc.approve(lockbox, type(uint256).max);
        // 10k exceeds any per-bridge limit (1k), proving the lockbox is unlimited.
        SpinXERC20Lockbox(lockbox).deposit(10_000e18);
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 10_000e18);
        assertEq(usdc.balanceOf(lockbox), 10_000e18);
    }

    function testLockboxWithdrawReleasesCollateral() public {
        MockStable usdc = new MockStable("USD Coin", "USDC", 18);
        address lockbox = _deployLockbox(usdc);

        usdc.mint(alice, 1_000e18);
        vm.startPrank(alice);
        usdc.approve(lockbox, type(uint256).max);
        SpinXERC20Lockbox(lockbox).deposit(1_000e18);
        // Withdrawing burns the caller's xERC20 via the lockbox, so the caller must approve the
        // lockbox on the xERC20 first (the burn-allowance path).
        token.approve(lockbox, 400e18);
        SpinXERC20Lockbox(lockbox).withdraw(400e18);
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 600e18);
        assertEq(usdc.balanceOf(alice), 400e18);
    }

    function testOnlyFactoryCanSetLockbox() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(IXERC20.IXERC20_NotFactory.selector);
        token.setLockbox(address(0x1234));
    }

    function testOnlyTokenOwnerCanDeployLockbox() public {
        MockStable junk = new MockStable("Junk", "JUNK", 18);
        vm.prank(address(0xBAD));
        vm.expectRevert(SpinXERC20Factory.NotTokenOwner.selector);
        factory.deployLockbox(address(token), address(junk), bytes32("evil"));
        assertEq(token.lockbox(), address(0));
    }

    function testLockboxCanOnlyBeSetOnce() public {
        MockStable usdc = new MockStable("USD Coin", "USDC", 18);
        address first = _deployLockbox(usdc);
        assertEq(token.lockbox(), first);
        MockStable other = new MockStable("Other", "OTH", 18);
        vm.prank(owner);
        vm.expectRevert(IXERC20.IXERC20_LockboxAlreadySet.selector);
        factory.deployLockbox(address(token), address(other), bytes32("lb2"));
        assertEq(token.lockbox(), first);
    }

    function testOwnerIsTheIntendedOwnerNotFactory() public view {
        assertEq(token.owner(), owner);
        assertEq(token.FACTORY(), address(factory));
    }

    function testInvalidOwnerRejected() public {
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        vm.expectRevert(SpinXERC20Factory.InvalidOwner.selector);
        factory.deployXERC20("X", "X", 18, bytes32("x"), address(0), none, noneU, noneU);
        vm.expectRevert(SpinXERC20Factory.InvalidOwner.selector);
        factory.deployXERC20("X", "X", 18, bytes32("x"), address(factory), none, noneU, noneU);
    }

    function testDifferentNameSameSymbolIsADifferentAddress() public view {
        address a = factory.computeXERC20Address(address(this), "SPIN USD", "USDs", 18, bytes32("salt9"));
        address b = factory.computeXERC20Address(address(this), "Spin Dollar", "USDs", 18, bytes32("salt9"));
        assertTrue(a != b);
    }

    /* ─────────── decimals: the token must mirror its canonical (wAR = 12) ─────────── */

    function testDecimalsAreConstructorSetAndInTheAddress() public {
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        address p12 = factory.computeXERC20Address(address(this), "SPIN xwAR", "xwAR", 12, bytes32("w"));
        address p18 = factory.computeXERC20Address(address(this), "SPIN xwAR", "xwAR", 18, bytes32("w"));
        assertTrue(p12 != p18); // decimals are part of the initcode ⇒ part of the address
        SpinXERC20 xwar =
            SpinXERC20(factory.deployXERC20("SPIN xwAR", "xwAR", 12, bytes32("w"), owner, none, noneU, noneU));
        assertEq(address(xwar), p12);
        assertEq(xwar.decimals(), 12);
        assertEq(token.decimals(), 18);
    }

    function testLockboxWraps12DecimalCanonicalOneToOneInBaseUnits() public {
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        SpinXERC20 xwar =
            SpinXERC20(factory.deployXERC20("SPIN xwAR", "xwAR", 12, bytes32("w"), owner, none, noneU, noneU));
        MockWar war = new MockWar(alice);
        vm.prank(owner);
        address lb = factory.deployLockbox(address(xwar), address(war), bytes32("lbw"));
        vm.startPrank(alice);
        war.approve(lb, type(uint256).max);
        SpinXERC20Lockbox(lb).deposit(5 * 10 ** 12); // 5 wAR
        vm.stopPrank();
        assertEq(xwar.balanceOf(alice), 5 * 10 ** 12); // 5 xwAR — same base units, same decimals
        assertEq(xwar.decimals(), war.decimals());
        vm.startPrank(alice);
        xwar.approve(lb, 2 * 10 ** 12);
        SpinXERC20Lockbox(lb).withdraw(2 * 10 ** 12);
        vm.stopPrank();
        assertEq(war.balanceOf(lb), 3 * 10 ** 12);
        assertEq(xwar.balanceOf(alice), 3 * 10 ** 12);
    }

    function testBridgeLimitsAreInTokenBaseUnitsRegardlessOfDecimals() public {
        address[] memory none = new address[](0);
        uint256[] memory noneU = new uint256[](0);
        SpinXERC20 xwar =
            SpinXERC20(factory.deployXERC20("SPIN xwAR", "xwAR", 12, bytes32("w"), owner, none, noneU, noneU));
        vm.prank(owner);
        xwar.setLimits(bridgeA, 100 * 10 ** 12, 100 * 10 ** 12); // 100 wAR/day
        vm.prank(bridgeA);
        xwar.mint(alice, 100 * 10 ** 12);
        vm.prank(bridgeA);
        vm.expectRevert(IXERC20.IXERC20_NotHighEnoughLimits.selector);
        xwar.mint(alice, 1);
    }
}
