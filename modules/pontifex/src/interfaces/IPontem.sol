// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
/// @title IPontem — the adapter interface every bridge implements
interface IPontem {
    function transire(uint32 destinationNetwork, address destinationAddress, uint256 amount) external payable;
}
