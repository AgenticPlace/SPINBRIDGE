// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {IPontifex} from "../interfaces/IPontifex.sol";
import {IPons} from "../interfaces/IPons.sol";
import {Pons} from "./Pons.sol";
import {Custodia} from "./Custodia.sol";

/// @title Pontifex — bridge-builder factory. CREATE2 deterministic addresses.
/// @notice v1.1.0 — uses directTransferOwnership for consecration handoff
contract Pontifex is IPontifex {
    string public constant VERSION = "1.1.0";
    address public immutable override ponsImplementation;
    mapping(address => address) public custodiaOf;

    constructor() { ponsImplementation = address(new Pons()); }

    function consecrarePontem(string memory name, string memory symbol, uint256[] memory mintingLimits, uint256[] memory burningLimits, address[] memory pontems) external override returns (address ponsAddr) {
        if (mintingLimits.length != burningLimits.length) revert Pontifex_LimensMismatch();
        if (mintingLimits.length != pontems.length) revert Pontifex_PontemsMismatch();
        bytes32 salt = keccak256(abi.encodePacked(name, symbol, msg.sender));
        bytes memory initCode = abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(ponsImplementation, abi.encodeCall(Pons.initialize, (name, symbol, address(this)))));
        ponsAddr = Create2.deploy(0, salt, initCode);
        for (uint256 i = 0; i < pontems.length; i++) {
            IPons(ponsAddr).setLimens(pontems[i], mintingLimits[i], burningLimits[i]);
        }
        Pons(ponsAddr).directTransferOwnership(msg.sender);
        emit PonsConsecratus(ponsAddr, name, symbol);
    }

    function consecrareCustodiam(address ponsAddr, address underlyingAddr, bool isNativeFlag) external override returns (address custodiaAddr) {
        if (custodiaOf[ponsAddr] != address(0)) revert Pontifex_CustodiaAlreadyExists();
        bytes32 salt = keccak256(abi.encodePacked(ponsAddr, underlyingAddr, isNativeFlag));
        bytes memory initCode = abi.encodePacked(type(Custodia).creationCode, abi.encode(ponsAddr, underlyingAddr, isNativeFlag));
        custodiaAddr = Create2.deploy(0, salt, initCode);
        custodiaOf[ponsAddr] = custodiaAddr;
        IPons(ponsAddr).setCustodia(custodiaAddr);
        emit CustodiaConsecrata(custodiaAddr, ponsAddr, underlyingAddr, isNativeFlag);
    }

    function predicarePons(string memory name, string memory symbol, address deployer) external view returns (address) {
        bytes32 salt = keccak256(abi.encodePacked(name, symbol, deployer));
        bytes memory initCode = abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(ponsImplementation, abi.encodeCall(Pons.initialize, (name, symbol, address(this)))));
        return Create2.computeAddress(salt, keccak256(initCode));
    }
}
