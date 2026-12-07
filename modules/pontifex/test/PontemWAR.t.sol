// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Test} from "forge-std/Test.sol";
import {Pons} from "../src/core/Pons.sol";
import {Pontifex} from "../src/core/Pontifex.sol";
import {PontemWAR, IDrawbridgeGate} from "../src/adapters/PontemWAR.sol";

contract MockGate is IDrawbridgeGate {
    bool public open = true;
    function setOpen(bool o) external { open = o; }
    function isOpen() external view returns (bool) { return open; }
}

contract PontemWARTest is Test {
    Pontifex pontifex;
    Pons pons;
    PontemWAR pontem;
    MockGate gate;
    address issuer = makeAddr("issuer");
    address alice = makeAddr("alice");
    uint256 att1Key = 0xA11CE1;
    uint256 att2Key = 0xA11CE2;
    uint256 att3Key = 0xA11CE3;
    address att1; address att2; address att3;

    function setUp() public {
        att1 = vm.addr(att1Key); att2 = vm.addr(att2Key); att3 = vm.addr(att3Key);
        pontifex = new Pontifex();
        vm.startPrank(issuer);
        address[] memory b = new address[](0);
        uint256[] memory l = new uint256[](0);
        pons = Pons(pontifex.consecrarePontem("Pons wAR", "pwAR", l, l, b));
        vm.stopPrank();
        gate = new MockGate();
        address[] memory attestors = new address[](3);
        attestors[0] = att1; attestors[1] = att2; attestors[2] = att3;
        pontem = new PontemWAR(address(pons), address(gate), issuer, attestors, 2);
        vm.prank(issuer);
        pons.setLimens(address(pontem), 1_000_000e18, 1_000_000e18);
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(uint8(0x01), r, s, v); // schemeByte prefix
    }

    function _digest(uint32 net, address to, uint256 amt, uint256 nonce, uint64 src) internal view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            keccak256("Crossing(uint32 destinationNetwork,address destinationAddress,uint256 amount,uint256 nonce,uint64 sourceChainId)"),
            net, to, amt, nonce, src
        ));
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator(), structHash));
    }

    function _domainSeparator() internal view returns (bytes32) {
        return keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("PontemWAR"), keccak256("1"), block.chainid, address(pontem)
        ));
    }

    function test_AdventusWithThreshold() public {
        bytes32 digest = _digest(7, alice, 100e18, 0, 1);
        // Signers must be strictly ascending by address
        (address lo, uint256 loKey, address hi, uint256 hiKey) =
            att1 < att2 ? (att1, att1Key, att2, att2Key) : (att2, att2Key, att1, att1Key);
        lo; hi;
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sign(loKey, digest);
        sigs[1] = _sign(hiKey, digest);
        pontem.adventus(7, alice, 100e18, 0, 1, sigs);
        assertEq(pons.balanceOf(alice), 100e18);
    }

    function test_RevertBelowThreshold() public {
        bytes32 digest = _digest(7, alice, 100e18, 1, 1);
        bytes[] memory sigs = new bytes[](1);
        sigs[0] = _sign(att1Key, digest);
        vm.expectRevert(PontemWAR.PontemWAR_ThresholdNotMet.selector);
        pontem.adventus(7, alice, 100e18, 1, 1, sigs);
    }

    function test_ReplayBlocked() public {
        test_AdventusWithThreshold();
        bytes32 digest = _digest(7, alice, 100e18, 0, 1);
        (uint256 loKey, uint256 hiKey) = att1 < att2 ? (att1Key, att2Key) : (att2Key, att1Key);
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sign(loKey, digest);
        sigs[1] = _sign(hiKey, digest);
        vm.expectRevert(PontemWAR.PontemWAR_AlreadyClaimed.selector);
        pontem.adventus(7, alice, 100e18, 0, 1, sigs);
    }

    function test_GateClosedHaltsAdmission() public {
        gate.setOpen(false);
        bytes[] memory sigs = new bytes[](0);
        vm.expectRevert(PontemWAR.PontemWAR_GateClosed.selector);
        pontem.adventus(7, alice, 100e18, 2, 1, sigs);
    }

    function test_UnknownSchemeReverts() public {
        bytes32 digest = _digest(7, alice, 100e18, 3, 1);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(att1Key, digest);
        bytes[] memory sigs = new bytes[](1);
        sigs[0] = abi.encodePacked(uint8(0x02), r, s, v); // future PQ byte, not yet live
        vm.expectRevert(PontemWAR.PontemWAR_UnknownScheme.selector);
        pontem.adventus(7, alice, 100e18, 3, 1, sigs);
    }
}
