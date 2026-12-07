// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Pons} from "../src/core/Pons.sol";
import {Custodia} from "../src/core/Custodia.sol";
import {Pontifex} from "../src/core/Pontifex.sol";
import {IPontifex} from "../src/interfaces/IPontifex.sol";

contract Worthless is ERC20 {
    uint8 internal immutable _d;
    constructor(uint8 d) ERC20("Worthless", "ZERO") { _d = d; }
    function decimals() public view override returns (uint8) { return _d; }
    function mint(address to, uint256 a) external { _mint(to, a); }
}

/// @notice Who may attach a Custodia to a Pons. A Custodia mints without a limit, and a Pons takes exactly one,
///         so in v1.1.0 a stranger could attach one over a token of their own and mint any supply.
contract CustodiaAccessTest is Test {
    Pontifex pontifex;
    Pons pons;
    address issuer = makeAddr("issuer");
    address mallory = makeAddr("mallory");

    function setUp() public {
        pontifex = new Pontifex();
        address[] memory b = new address[](0);
        uint256[] memory l = new uint256[](0);
        vm.prank(issuer);
        pons = Pons(pontifex.consecrarePontem("Pons USDC", "pUSDC", l, l, b));
    }

    function test_StrangerCannotAttachACustodia() public {
        Worthless w = new Worthless(18);
        vm.prank(mallory);
        vm.expectRevert(IPontifex.Pontifex_NotPonsOwner.selector);
        pontifex.consecrareCustodiam(address(pons), address(w), false);
        assertEq(pons.custodia(), address(0), "no custodia was set");
    }

    function test_OwnerAttachesOnce() public {
        Worthless real = new Worthless(18);
        vm.startPrank(issuer);
        address c = pontifex.consecrareCustodiam(address(pons), address(real), false);
        assertEq(pons.custodia(), c);
        vm.expectRevert(IPontifex.Pontifex_CustodiaAlreadyExists.selector);
        pontifex.consecrareCustodiam(address(pons), address(real), false);
        vm.stopPrank();
    }

    function test_ANewOwnerAttachesNotTheOldOne() public {
        Worthless real = new Worthless(18);
        address next = makeAddr("next");
        vm.prank(issuer);
        pons.transferOwnership(next);
        vm.prank(next);
        pons.acceptOwnership();
        vm.prank(issuer);
        vm.expectRevert(IPontifex.Pontifex_NotPonsOwner.selector);
        pontifex.consecrareCustodiam(address(pons), address(real), false);
        vm.prank(next);
        pontifex.consecrareCustodiam(address(pons), address(real), false);
    }

    function test_UnderlyingMustBeAContract() public {
        vm.prank(issuer);
        vm.expectRevert(IPontifex.Pontifex_NoUnderlying.selector);
        pontifex.consecrareCustodiam(address(pons), makeAddr("nothing here"), false);
    }

    function test_UnderlyingMustHaveThePonsDecimals() public {
        Worthless six = new Worthless(6); // USDC-shaped: a 1:1 lockbox would misstate every balance by 10^12
        vm.prank(issuer);
        vm.expectRevert(abi.encodeWithSelector(IPontifex.Pontifex_DecimalsMismatch.selector, uint8(18), uint8(6)));
        pontifex.consecrareCustodiam(address(pons), address(six), false);
    }

    function test_NativeNeedsNoUnderlyingContract() public {
        vm.prank(issuer);
        address c = pontifex.consecrareCustodiam(address(pons), address(0), true);
        vm.deal(mallory, 1 ether);
        vm.prank(mallory);
        Custodia(payable(c)).depositNative{value: 1 ether}();
        assertEq(pons.balanceOf(mallory), 1 ether);
    }
}
