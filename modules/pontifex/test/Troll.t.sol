// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Test} from "forge-std/Test.sol";
import {Troll} from "../src/core/Troll.sol";
import {Aerarium} from "../src/treasury/Aerarium.sol";
import {ITroll} from "../src/interfaces/ITroll.sol";

contract TrollTest is Test {
    Troll troll;
    Aerarium aerariumC;
    address owner = makeAddr("owner");
    address custodiaFund = makeAddr("custodiaFund");
    address praemiaFund = makeAddr("praemiaFund");
    address payer = makeAddr("payer");
    uint256 constant AURUM = 1_618_033_988_749_894_848;

    function setUp() public {
        aerariumC = new Aerarium(owner, custodiaFund, praemiaFund);
        troll = new Troll(owner, address(aerariumC));
        vm.deal(payer, 100 ether);
    }

    function test_EthHopExample() public view {
        uint256 base = 46_000_000_000_000;
        assertEq(troll.quaerere(base), 1_618_033_988_749);
        assertEq(base + troll.quaerere(base), 47_618_033_988_749);
    }

    function test_PolHopExample() public view {
        uint256 base = 2_000_000_000_000_000;
        assertEq(troll.quaerere(base), 1_618_033_988_749_894);
        assertEq(base + troll.quaerere(base), 3_618_033_988_749_894);
    }

    function test_TollCappedAtBase() public view {
        assertEq(troll.quaerere(1 ether), 1 ether);
    }

    function test_FlatMinimum_DefeatsManipulation() public {
        // Sparse baseCost (46...001) would pay 1 wei without the floor
        assertEq(troll.quaerere(46_000_000_000_001), 1);
        vm.prank(owner);
        troll.setFlatMinimum(1e12);
        assertEq(troll.quaerere(46_000_000_000_001), 1e12, "manipulator pays floor");
        // Round baseCost unaffected (phi toll > floor)
        assertEq(troll.quaerere(46_000_000_000_000), 1_618_033_988_749);
    }

    function test_FlatMinimum_StillCappedAtBase() public {
        vm.prank(owner);
        troll.setFlatMinimum(1e12);
        assertEq(troll.quaerere(100), 100, "floor capped at baseCost");
    }

    function test_ExigereToAerariumAndDistribute() public {
        uint256 base = 46_000_000_000_000;
        uint256 toll = troll.quaerere(base);
        vm.prank(payer);
        troll.exigere{value: toll}(base);
        assertEq(address(aerariumC).balance, toll);
        aerariumC.distribuere(); // permissionless
        assertEq(custodiaFund.balance, (toll * 7000) / 10_000);
        assertEq(praemiaFund.balance, toll - (toll * 7000) / 10_000);
    }

    function test_CustomRateAndCaps() public {
        vm.startPrank(owner);
        troll.setRate(0.01e18);
        assertEq(troll.quaerere(100 ether), 1 ether);
        vm.expectRevert(ITroll.Troll_RateExceedsMaximum.selector);
        troll.setRate(0.2e18);
        troll.setMaxCustomRate(0.25e18);
        troll.setRate(0.2e18);
        vm.expectRevert(ITroll.Troll_RateExceedsMaximum.selector);
        troll.setMaxCustomRate(0.4e18);
        vm.stopPrank();
    }

    function testFuzz_TollNeverExceedsBase(uint256 base) public view {
        base = bound(base, 1, 1e30);
        assertLe(troll.quaerere(base), base);
    }

    function testFuzz_RoundCostFormula(uint8 d, uint8 tz) public view {
        d = uint8(bound(uint256(d), 2, 9));
        tz = uint8(bound(uint256(tz), 1, 30));
        uint256 base = uint256(d) * (10 ** uint256(tz));
        assertEq(troll.quaerere(base), (AURUM * (10 ** uint256(tz))) / 1e18);
    }
}
