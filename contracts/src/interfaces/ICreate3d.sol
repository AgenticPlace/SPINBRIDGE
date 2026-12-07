// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ICreate3d — the deterministic deploy factory SPINBRIDGE's Create3d token path deploys through.
/// @author Professor Codephreak
/// @notice One address per (deployer, salt) on every chain where the factory sits at the same address,
///         whatever the bytecode and constructor arguments of the contract deployed. The factory's source
///         is in `contracts/create3d/Create3d.sol` and its published creation code in
///         `contracts/artifacts/create3d/Create3d.json`.
interface ICreate3d {
    /// @notice Deploy `creationCode` (bytecode ++ constructor arguments) at the address of (msg.sender, salt).
    ///         Reverts `AlreadyDeployed(address)` if occupied, `InitFailed()` if the constructor reverts.
    function deploy(bytes32 salt, bytes calldata creationCode) external payable returns (address deployed);

    /// @notice The address (deployer, salt) deploys to. The same on every chain, before anything is deployed.
    function addressOf(address deployer, bytes32 salt) external view returns (address);

    /// @notice Whether that address holds code on this chain.
    function isDeployed(address deployer, bytes32 salt) external view returns (bool);
}
