// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
interface ICustodia {
    error Custodia_NotNative();
    error Custodia_Native();
    error Custodia_NativeTransferFailed();
    event Iungere(address indexed user, uint256 amount);
    event Solvere(address indexed user, uint256 amount);
    function deposit(uint256 amount) external;
    function depositTo(address to, uint256 amount) external;
    function depositNative() external payable;
    function depositNativeTo(address to) external payable;
    function withdraw(uint256 amount) external;
    function withdrawTo(address to, uint256 amount) external;
    function pons() external view returns (address);
    function underlying() external view returns (address);
    function isNative() external view returns (bool);
}
