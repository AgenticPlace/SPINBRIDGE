// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Pons} from "../src/core/Pons.sol";
import {Custodia} from "../src/core/Custodia.sol";
import {Pontifex} from "../src/core/Pontifex.sol";
import {IPons} from "../src/interfaces/IPons.sol";

contract MockERC20 is ERC20 {
    constructor() ERC20("Mock USDC", "USDC") {}
    function mint(address to, uint256 a) external { _mint(to, a); }
}
contract MockPontem {
    IPons public immutable pons;
    constructor(address p) { pons = IPons(p); }
    function callMint(address to, uint256 a) external { pons.mint(to, a); }
    function callBurn(address f, uint256 a) external { pons.burn(f, a); }
}

contract PontifexTest is Test {
    Pontifex pontifex;
    Pons pons;
    Custodia custodia;
    MockERC20 underlying;
    MockPontem pontemA;
    address issuer = makeAddr("issuer");
    address alice = makeAddr("alice");
    uint256 constant LIMIT = 1_000_000e18;

    function setUp() public {
        pontifex = new Pontifex();
        underlying = new MockERC20();
        vm.startPrank(issuer);
        address[] memory b = new address[](0);
        uint256[] memory l = new uint256[](0);
        pons = Pons(pontifex.consecrarePontem("Pons USDC", "pUSDC", l, l, b));
        custodia = Custodia(payable(pontifex.consecrareCustodiam(address(pons), address(underlying), false)));
        vm.stopPrank();
        pontemA = new MockPontem(address(pons));
        vm.prank(issuer);
        pons.setLimens(address(pontemA), LIMIT, LIMIT);
        underlying.mint(alice, 100_000e18);
    }

    function test_OwnershipTransferredToIssuer() public view {
        assertEq(pons.owner(), issuer, "Ownable2Step handoff via directTransferOwnership");
    }

    function test_DepositWithdrawSymmetry() public {
        vm.startPrank(alice);
        underlying.approve(address(custodia), 5_000e18);
        custodia.deposit(5_000e18);
        assertEq(pons.balanceOf(alice), 5_000e18);
        pons.approve(address(custodia), 5_000e18);
        custodia.withdraw(5_000e18);
        vm.stopPrank();
        assertEq(pons.balanceOf(alice), 0);
        assertEq(underlying.balanceOf(alice), 100_000e18);
    }

    function test_LimenEnforced() public {
        pontemA.callMint(alice, 100e18);
        assertEq(pons.balanceOf(alice), 100e18);
        vm.expectRevert(IPons.Pons_LimenExceeded.selector);
        pontemA.callMint(alice, LIMIT + 1);
    }

    function test_LimenReplenishes() public {
        pontemA.callMint(alice, LIMIT);
        assertEq(pons.mintingCurrentLimitOf(address(pontemA)), 0);
        vm.warp(block.timestamp + 1 days);
        assertEq(pons.mintingCurrentLimitOf(address(pontemA)), LIMIT);
    }

    function test_RevocationInstant() public {
        vm.prank(issuer);
        pons.setLimens(address(pontemA), 0, 0);
        vm.expectRevert(IPons.Pons_LimenExceeded.selector);
        pontemA.callMint(alice, 1);
    }

    function test_TwoStepOwnership() public {
        address newOwner = makeAddr("newOwner");
        vm.prank(issuer);
        pons.transferOwnership(newOwner);
        assertEq(pons.owner(), issuer, "still issuer until accepted");
        vm.prank(newOwner);
        pons.acceptOwnership();
        assertEq(pons.owner(), newOwner);
    }

    function testFuzz_DepositWithdraw(uint256 amount) public {
        amount = bound(amount, 1, 50_000e18);
        vm.startPrank(alice);
        underlying.approve(address(custodia), amount);
        custodia.deposit(amount);
        pons.approve(address(custodia), amount);
        custodia.withdraw(amount);
        vm.stopPrank();
        assertEq(pons.balanceOf(alice), 0);
    }
}
