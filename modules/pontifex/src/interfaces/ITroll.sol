// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
interface ITroll {
    error Troll_AerariumZero();
    error Troll_NativeTransferFailed();
    error Troll_RateExceedsMaximum();
    event Portorium(address indexed payer, uint256 baseCost, uint256 portorium);
    event AerariumSet(address indexed previous, address indexed current);
    event RateSet(uint256 previous, uint256 current);
    event FlatMinimumSet(uint256 previous, uint256 current);
    function quaerere(uint256 baseCost) external view returns (uint256 toll);
    function quaerereRoute(uint256[] calldata baseCosts) external view returns (uint256[] memory tolls);
    function exigere(uint256 baseCost) external payable;
    function setAerarium(address newAerarium) external;
    function setRate(uint256 rate) external;
    function aerarium() external view returns (address);
    function customRate() external view returns (uint256);
    function AURUM_E18() external pure returns (uint256);
}
