// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
interface IPontifex {
    error Pontifex_LimensMismatch();
    error Pontifex_PontemsMismatch();
    error Pontifex_CustodiaAlreadyExists();
    error Pontifex_NotPonsOwner();
    error Pontifex_NoUnderlying();
    error Pontifex_DecimalsMismatch(uint8 pons, uint8 underlying);
    event PonsConsecratus(address indexed pons, string name, string symbol);
    event CustodiaConsecrata(address indexed custodia, address indexed pons, address indexed underlying, bool isNative);
    function consecrarePontem(string memory name, string memory symbol, uint256[] memory mintingLimits, uint256[] memory burningLimits, address[] memory pontems) external returns (address pons);
    function consecrareCustodiam(address pons, address underlying, bool isNative) external returns (address custodia);
    function ponsImplementation() external view returns (address);
}
