// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IPons} from "../interfaces/IPons.sol";
import {IPontem} from "../interfaces/IPontem.sol";

/// @title IDrawbridgeGate — the wARbridge admission seam
/// @notice The drawbridge can be raised (gate closed) or lowered (gate open).
///         wARbridge's IDrawbridgeGate lets governance halt admission without
///         touching signature logic — separation of pause policy from crypto.
interface IDrawbridgeGate {
    function isOpen() external view returns (bool);
}

/// @title PontemWAR — wARbridge threshold-signature adapter (SigillumTier 2)
/// @notice v1.1.0 — integrates the wARbridge EIP-712 threshold-signature system
///         as a Pontem for routes the AggLayer cannot reach (Arweave/AR.IO side).
///
///         wARbridge design inherited here:
///         1. EIP-712 typed structured signing (domain-separated per chain)
///         2. k-of-n threshold verification over an attestor set
///         3. schemeByte dispatch: sig[0] selects the verification scheme.
///            0x01 = ECDSA/secp256k1 (live). Future bytes reserve dispatch
///            slots for post-quantum schemes (Falcon/Dilithium) so that
///            EIP-8141-era signatures can be admitted WITHOUT redeploying —
///            only a new verifier branch behind the same byte switch.
///         4. IDrawbridgeGate seam: admission can be halted by governance
///            independently of signature verification.
///
///         Trust model: k-of-n external attestors (weaker than AggLayer's
///         pessimistic proofs) — therefore registered at SigillumTier
///         XERC20_LIMITED with conservative Limens. Even total attestor
///         compromise is bounded by the Pons daily mint Limen.
contract PontemWAR is IPontem, EIP712 {
    using ECDSA for bytes32;

    string public constant VERSION = "1.1.0";
    uint8 public constant SCHEME_ECDSA = 0x01;

    error PontemWAR_GateClosed();
    error PontemWAR_ZeroAmount();
    error PontemWAR_ThresholdNotMet();
    error PontemWAR_UnknownScheme();
    error PontemWAR_AlreadyClaimed();
    error PontemWAR_NotIssuer();
    error PontemWAR_BadAttestor();

    IPons public immutable pons;
    IDrawbridgeGate public immutable gate;
    address public immutable issuer;
    uint256 public immutable threshold;               // k in k-of-n
    mapping(address => bool) public isAttestor;       // the n attestor set
    mapping(bytes32 => bool) public claimed;          // replay protection

    bytes32 private constant CROSSING_TYPEHASH = keccak256(
        "Crossing(uint32 destinationNetwork,address destinationAddress,uint256 amount,uint256 nonce,uint64 sourceChainId)"
    );

    event Transitus(address indexed sender, uint32 destinationNetwork, address destinationAddress, uint256 amount, uint256 nonce);
    event Adventus(bytes32 indexed crossingId, address destinationAddress, uint256 amount);

    uint256 public outboundNonce;

    constructor(address pons_, address gate_, address issuer_, address[] memory attestors_, uint256 threshold_) EIP712("PontemWAR", "1") {
        pons = IPons(pons_);
        gate = IDrawbridgeGate(gate_);
        issuer = issuer_;
        threshold = threshold_;
        for (uint256 i = 0; i < attestors_.length; i++) {
            if (attestors_[i] == address(0)) revert PontemWAR_BadAttestor();
            isAttestor[attestors_[i]] = true;
        }
    }

    /// @notice Outbound: burn Pons and emit crossing event for wARbridge relayers.
    function transire(uint32 destinationNetwork, address destinationAddress, uint256 amount) external payable override {
        if (!gate.isOpen()) revert PontemWAR_GateClosed();
        if (amount == 0) revert PontemWAR_ZeroAmount();
        pons.burn(msg.sender, amount);
        emit Transitus(msg.sender, destinationNetwork, destinationAddress, amount, outboundNonce++);
    }

    /// @notice Inbound: mint Pons after verifying k-of-n attestor signatures.
    /// @param sigs Each signature is prefixed with a schemeByte (sig[0]).
    ///        0x01 = ECDSA over the EIP-712 digest. Future schemeBytes
    ///        dispatch to PQ verifiers without contract redeployment.
    function adventus(
        uint32 destinationNetwork,
        address destinationAddress,
        uint256 amount,
        uint256 nonce,
        uint64 sourceChainId,
        bytes[] calldata sigs
    ) external {
        if (!gate.isOpen()) revert PontemWAR_GateClosed();
        if (amount == 0) revert PontemWAR_ZeroAmount();

        bytes32 structHash = keccak256(abi.encode(CROSSING_TYPEHASH, destinationNetwork, destinationAddress, amount, nonce, sourceChainId));
        bytes32 digest = _hashTypedDataV4(structHash);
        if (claimed[digest]) revert PontemWAR_AlreadyClaimed();
        claimed[digest] = true;

        uint256 valid;
        address lastSigner = address(0); // enforce strictly ascending signers = no duplicates
        for (uint256 i = 0; i < sigs.length; i++) {
            bytes calldata sig = sigs[i];
            uint8 scheme = uint8(sig[0]);
            if (scheme == SCHEME_ECDSA) {
                address signer = digest.recover(sig[1:]);
                if (signer <= lastSigner || !isAttestor[signer]) continue;
                lastSigner = signer;
                valid++;
            } else {
                // Reserved for post-quantum schemes (EIP-8141 readiness).
                revert PontemWAR_UnknownScheme();
            }
        }
        if (valid < threshold) revert PontemWAR_ThresholdNotMet();

        pons.mint(destinationAddress, amount);
        emit Adventus(digest, destinationAddress, amount);
    }
}
