// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SpinBridgeMessage} from "../SpinBridgeMessage.sol";

/// @title ISpinBridge — the SPINBRIDGE gateway surface (one instance per chain, same address everywhere).
interface ISpinBridge {
    /* ─────────── events ─────────── */

    event Sent(
        bytes32 indexed opId,
        uint256 indexed dstChainId,
        address indexed recipient,
        SpinBridgeMessage.Message message
    );
    event Delivered(
        bytes32 indexed opId,
        uint256 indexed srcChainId,
        address indexed recipient,
        address dstToken,
        uint256 amount
    );
    event AttestersSet(uint64 indexed epoch, address[] attesters, uint256 threshold);
    event PeerSet(uint256 indexed chainId, address peer);
    event RouteSet(address indexed localToken, uint256 indexed remoteChainId, address remoteToken);
    event LockboxSet(address indexed xToken, address lockbox);
    event GuardianSet(address guardian);
    event PowersRenounced(uint256 powers, uint256 renounced);

    /* ─────────── errors ─────────── */

    error ZeroAddress();
    error ZeroAmount();
    error UnknownPeer();
    error UnknownRoute();
    error WrongDestinationChain();
    error WrongDestinationBridge();
    error AlreadyDelivered();
    error InsufficientSignatures();
    error TooManySignatures();
    error InvalidSignature();
    error SignersNotAscending();
    error NotAttester(address signer);
    error InvalidThreshold();
    error TooManyAttesters();
    error DuplicateAttester();
    error NotGuardian();
    error SelfPeer();
    error LockboxMismatch();
    error NoLockbox();
    error PowerRenounced();
    error UnknownPower();

    /* ─────────── value paths ─────────── */

    function send(address token, uint256 amount, uint256 dstChainId, address recipient)
        external
        returns (bytes32 opId);
    function sendCanonical(address xToken, uint256 amount, uint256 dstChainId, address recipient)
        external
        returns (bytes32 opId);
    /// @notice As `send`, with `payloadHash` carried in the signed message (0 = none). The recipient — an
    ///         arrival contract — settles only an order that hashes to it; the bridge never reads it.
    function sendWithPayload(
        address token,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        bytes32 payloadHash
    ) external returns (bytes32 opId);
    function sendCanonicalWithPayload(
        address xToken,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        bytes32 payloadHash
    ) external returns (bytes32 opId);
    function deliver(SpinBridgeMessage.Message calldata m, bytes[] calldata sigs) external;

    /* ─────────── views ─────────── */

    function hashMessage(SpinBridgeMessage.Message calldata m, uint64 epoch)
        external
        view
        returns (bytes32);
    function opIdOf(uint256 srcChainId, address srcBridge, uint256 nonce) external pure returns (bytes32);
    function attesters() external view returns (address[] memory);
    function attesterCount() external view returns (uint256);
    function isAttester(address a) external view returns (bool);
    function threshold() external view returns (uint256);
    function attesterEpoch() external view returns (uint64);
    function peers(uint256 chainId) external view returns (address);
    function routes(address localToken, uint256 remoteChainId) external view returns (address);
    function lockboxOf(address xToken) external view returns (address);
    function delivered(bytes32 opId) external view returns (bool);
    function outboundNonce() external view returns (uint256);
    function guardian() external view returns (address);
    function renounced() external view returns (uint256);
    function renounce(uint256 powers) external;
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}
