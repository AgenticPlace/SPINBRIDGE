// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
interface IOmnipons {
    error Omnipons_PontemNotRegistered();
    error Omnipons_DestinationUnreachable();
    error Omnipons_LimenInsufficient();
    error Omnipons_DeadlineExpired();
    event PontemRegistered(bytes32 indexed pontemId, address pontem, uint8 sigillumTier);
    event Transitus(address indexed sender, address indexed pons, bytes32 indexed pontemId, uint64 destinationChainId, address destinationAddress, uint256 amount);
    enum SigillumTier { AGGLAYER, CCTP, XERC20_LIMITED, EXTERNAL_VALIDATOR }
    struct PontemRegistration { address pontem; SigillumTier sigillumTier; bool active; }
    /// @dev v1.0.0: bridgeFee explicit for exact toll computation
    struct TransitOrder {
        address pons;
        uint256 amount;
        uint64  destinationChainId;
        address destinationAddress;
        bytes32 pontemId;
        uint8   maxSigillumTier;
        uint256 deadline;
        bytes   pontemData;
        uint256 bridgeFee;
    }
    function transire(TransitOrder calldata order) external payable;
    function eligePontem(address pons, uint64 destinationChainId, uint256 amount, uint8 maxSigillumTier) external view returns (bytes32 pontemId);
    function registrarePontem(bytes32 pontemId, address pontem, SigillumTier sigillumTier) external;
    function revocarePontem(bytes32 pontemId) external;
}
