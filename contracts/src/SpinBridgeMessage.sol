// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title SpinBridgeMessage — the one message SPINBRIDGE carries, and how it is hashed.
/// @notice A `Message` is created on the SOURCE chain by `SpinBridge.send` (burn) and consumed on the
///         DESTINATION chain by `SpinBridge.deliver` (mint) once ≥ threshold attesters have signed
///         it. Every field that a destination must check to refuse a misdirected or forged message
///         is IN the message, so attesters sign exactly what the destination enforces:
///
///           srcChainId/srcBridge  — where it came from (dst checks `peers[srcChainId] == srcBridge`)
///           dstChainId/dstBridge  — where it may be delivered (dst checks both against itself)
///           srcToken/dstToken     — the route (dst checks `routes[dstToken][srcChainId] == srcToken`)
///           sender/recipient      — who burned, who receives the mint
///           amount                — the amount burned at the source (SPINBRIDGE takes no fee: BANKON PHI is
///                                   charged by SPINTRADE's route, in the native coin, on top)
///           nonce                 — the source bridge's outbound counter → unique opId
///           payloadHash           — 0 for a plain transfer; for a swap-on-arrival route, the hash of the
///                                   order the destination's arrival contract (SPINTRADE SpinArrival) must be
///                                   handed. The bridge never interprets it and never calls anything with it.
///
///         The typed-data struct that attesters sign adds `epoch` (the destination's attester-set
///         epoch) so a rotation of the attester set invalidates every outstanding signature. `epoch`
///         is deliberately NOT part of the opId: an undelivered message keeps its identity across a
///         rotation and can simply be re-attested by the new set (liveness recovery, no orphaned
///         funds).
library SpinBridgeMessage {
    struct Message {
        uint256 srcChainId;
        address srcBridge;
        uint256 dstChainId;
        address dstBridge;
        address srcToken;
        address dstToken;
        address sender;
        address recipient;
        uint256 amount;
        uint256 nonce;
        bytes32 payloadHash;
    }

    /// @dev keccak256("SpinBridgeMessage(uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash,uint64 epoch)")
    bytes32 internal constant MESSAGE_TYPEHASH = keccak256(
        "SpinBridgeMessage(uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash,uint64 epoch)"
    );

    /// @notice EIP-712 struct hash of `m` under attester-set `epoch`.
    function structHash(Message memory m, uint64 epoch) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                MESSAGE_TYPEHASH,
                m.srcChainId,
                m.srcBridge,
                m.dstChainId,
                m.dstBridge,
                m.srcToken,
                m.dstToken,
                m.sender,
                m.recipient,
                m.amount,
                m.nonce,
                m.payloadHash,
                epoch
            )
        );
    }

    /// @notice The message's identity: unique per (source chain, source bridge, nonce). Used as the
    ///         replay-guard key on the destination.
    function opIdOf(uint256 srcChainId, address srcBridge, uint256 nonce) internal pure returns (bytes32) {
        return keccak256(abi.encode(srcChainId, srcBridge, nonce));
    }

    function opId(Message memory m) internal pure returns (bytes32) {
        return opIdOf(m.srcChainId, m.srcBridge, m.nonce);
    }
}
