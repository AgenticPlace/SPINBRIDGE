// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import {IXERC20} from "./interfaces/IXERC20.sol";
import {ISpinBridge} from "./interfaces/ISpinBridge.sol";
import {SpinBridgeMessage} from "./SpinBridgeMessage.sol";

interface ISpinLockbox {
    function XERC20() external view returns (address);
    function ERC20() external view returns (address);
    function depositTo(address to, uint256 amount) external;
}

/// @title SpinBridge — the SPINBRIDGE gateway. One per chain, same address on every chain.
/// @notice A clean-room, licence-clean EVM↔EVM burn-and-mint bridge:
///
///           SOURCE:      user → `send()`      → burn xERC20 (this bridge's BURN limit) → `Sent(opId, Message)`
///           ATTESTERS:   ≥ threshold of an M-of-N set sign the Message under the DESTINATION's EIP-712 domain
///           DESTINATION: anyone → `deliver()` → verify M-of-N → mint xERC20 (this bridge's MINT limit)
///
///         Settlement model = validator set (M-of-N attestations verified on-chain). Token layer =
///         xERC20 / ERC-7281, so the token issuer — not this bridge — decides how much this bridge may
///         mint or burn per day. Those per-bridge limits are the blast-radius bound: a full attester-set
///         compromise can mint at most one day's limit on each chain before the guardian pauses.
///
///         What this contract deliberately does NOT have (each is a named exploit class — see docs/SECURITY.md):
///           • no upgradeability / proxy admin              (Poly, Multichain classes)
///           • no user-supplied call targets or calldata     (LI.FI, Socket, Poly classes)
///           • no standing token approvals held by the bridge (Socket class)
///           • no zero-default trust: attesters and threshold are set at construction; every
///             `deliver` checks peer, route, dst chain, dst bridge, replay, epoch and signer set
///             (Nomad, BNB, Wormhole classes)
///           • no signature malleability / duplicate-signer threshold bypass: OZ ECDSA (low-s, v)
///             + strictly ascending unique signers (Nomad/BNB/Wormhole classes)
///
///         Governance: `owner` (Ownable2Step — intended to be handed to a multisig / OVERSEER) sets
///         attesters, peers, routes, lockboxes, guardian, and unpauses. `guardian` is a fast
///         single-key STOP (pause only). Attester rotation bumps `attesterEpoch`, invalidating all
///         outstanding signatures; undelivered messages keep their opId and are re-attested.
///
///         The owner cannot be made to compromise the bridge for ever: each power that could mint or
///         misroute value is a POWER_ bit the owner can give up with `renounce(powers)`, one way.
///         What only stops or narrows the bridge stays: pause, and setting a peer, route or lockbox
///         to zero.
contract SpinBridge is ISpinBridge, Ownable2Step, Pausable, ReentrancyGuard, EIP712 {
    using SafeERC20 for IERC20;
    using SpinBridgeMessage for SpinBridgeMessage.Message;

    /* ─────────── constants / immutables ─────────── */

    /// @notice Upper bound on the attester set (bounds the signature loop).
    uint256 public constant MAX_ATTESTERS = 32;

    /// @notice Replace the attester set and threshold (`setAttesters`).
    uint256 public constant POWER_ATTESTERS = 1;
    /// @notice Trust a bridge on another chain (`setPeer` to a nonzero address).
    uint256 public constant POWER_PEERS = 2;
    /// @notice Map a local token to a remote one (`setRoute` to a nonzero address).
    uint256 public constant POWER_ROUTES = 4;
    /// @notice Register a lockbox for the canonical path (`setLockbox` to a nonzero address).
    uint256 public constant POWER_LOCKBOXES = 8;
    /// @notice Appoint, replace or remove the guardian (`setGuardian`).
    uint256 public constant POWER_GUARDIAN = 16;
    uint256 public constant ALL_POWERS = 31;

    /// @notice The powers given up so far, as a sum of the POWER_ constants. Bits are only ever added.
    uint256 public renounced;

    /* ─────────── attester set ─────────── */

    address[] private _attesters;
    mapping(address => bool) public isAttester;
    uint256 public threshold;
    uint64 public attesterEpoch;

    /* ─────────── wiring ─────────── */

    /// @notice remote chainId → the SpinBridge on that chain (same address everywhere by CREATE2, but explicit).
    mapping(uint256 => address) public peers;
    /// @notice local token → remote chainId → the token it maps to on that chain.
    mapping(address => mapping(uint256 => address)) public routes;
    /// @notice xERC20 → its lockbox on THIS chain (only where the canonical asset lives).
    mapping(address => address) public lockboxOf;

    /* ─────────── accounting ─────────── */

    mapping(bytes32 => bool) public delivered;
    uint256 public outboundNonce;
    address public guardian;

    /* ─────────── construction ─────────── */

    /// @param owner_        Governance (Ownable2Step). Chain-agnostic so initcode is identical everywhere.
    /// @param attesters_    Initial attester set (unique, nonzero, ≤ MAX_ATTESTERS).
    /// @param threshold_    Signatures required per delivery (1 ≤ threshold ≤ n).
    /// @dev SPINBRIDGE takes no fee. The one BANKON fee, BANKON PHI, is charged in the native coin by the
    ///      SPINTRADE contract that starts a transfer (SpinRoute), never out of the bridged amount.
    constructor(address owner_, address[] memory attesters_, uint256 threshold_)
        Ownable(owner_)
        EIP712("SpinBridge", "1")
    {
        _setAttesters(attesters_, threshold_);
    }

    /* ─────────── value path: source ─────────── */

    /// @inheritdoc ISpinBridge
    function send(address token, uint256 amount, uint256 dstChainId, address recipient)
        external
        nonReentrant
        whenNotPaused
        returns (bytes32 opId)
    {
        return _send(token, msg.sender, amount, dstChainId, recipient, msg.sender, bytes32(0));
    }

    /// @inheritdoc ISpinBridge
    /// @dev As `send`, carrying `payloadHash` in the signed message: the destination's arrival contract
    ///      (the `recipient`) settles only an order that hashes to it. The bridge never reads it.
    function sendWithPayload(
        address token,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        bytes32 payloadHash
    ) external nonReentrant whenNotPaused returns (bytes32 opId) {
        return _send(token, msg.sender, amount, dstChainId, recipient, msg.sender, payloadHash);
    }

    /// @inheritdoc ISpinBridge
    /// @dev The one-transaction path for a CANONICAL asset (e.g. SCIEN·TIFIC on Ethereum): pull the
    ///      canonical token, wrap it through the owner-registered lockbox into the xERC20 (unlimited,
    ///      fully collateralised), then burn that xERC20 exactly as `send` would. The only external
    ///      targets are the registered lockbox and its immutable canonical token — never user input.
    function sendCanonical(address xToken, uint256 amount, uint256 dstChainId, address recipient)
        external
        nonReentrant
        whenNotPaused
        returns (bytes32 opId)
    {
        return _sendCanonical(xToken, amount, dstChainId, recipient, bytes32(0));
    }

    /// @inheritdoc ISpinBridge
    function sendCanonicalWithPayload(
        address xToken,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        bytes32 payloadHash
    ) external nonReentrant whenNotPaused returns (bytes32 opId) {
        return _sendCanonical(xToken, amount, dstChainId, recipient, payloadHash);
    }

    function _sendCanonical(
        address xToken,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        bytes32 payloadHash
    ) internal returns (bytes32 opId) {
        address lockbox = lockboxOf[xToken];
        if (lockbox == address(0)) revert NoLockbox();
        if (amount == 0) revert ZeroAmount();

        IERC20 canonical = IERC20(ISpinLockbox(lockbox).ERC20());
        // F1: credit what actually arrived, never the requested amount (fee-on-transfer safe).
        uint256 before = canonical.balanceOf(address(this));
        canonical.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = canonical.balanceOf(address(this)) - before;

        // Exact, consumed-in-the-same-call approval — no standing allowance survives. The lockbox
        // itself credits ITS delta (a second fee-on-transfer hop), so measure what WE were minted.
        canonical.forceApprove(lockbox, received);
        uint256 xBefore = IERC20(xToken).balanceOf(address(this));
        ISpinLockbox(lockbox).depositTo(address(this), received);
        uint256 minted = IERC20(xToken).balanceOf(address(this)) - xBefore;

        return _send(xToken, address(this), minted, dstChainId, recipient, msg.sender, payloadHash);
    }

    /// @dev `from` is who holds the xERC20 being burned (the user, or this contract on the canonical
    ///      path); `sender` is who initiated (recorded in the message).
    function _send(
        address token,
        address from,
        uint256 amount,
        uint256 dstChainId,
        address recipient,
        address sender,
        bytes32 payloadHash
    ) internal returns (bytes32 opId) {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();
        address dstBridge = peers[dstChainId];
        if (dstBridge == address(0)) revert UnknownPeer();
        address dstToken = routes[token][dstChainId];
        if (dstToken == address(0)) revert UnknownRoute();

        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: block.chainid,
            srcBridge: address(this),
            dstChainId: dstChainId,
            dstBridge: dstBridge,
            srcToken: token,
            dstToken: dstToken,
            sender: sender,
            recipient: recipient,
            amount: amount,
            nonce: outboundNonce++,
            payloadHash: payloadHash
        });
        opId = m.opId();

        // Consumes THIS bridge's burn limit on the token (spends `from`'s allowance when from != this).
        IXERC20(token).burn(from, amount);

        emit Sent(opId, dstChainId, recipient, m);
    }

    /* ─────────── value path: destination ─────────── */

    /// @inheritdoc ISpinBridge
    /// @dev Permissionless: anyone holding ≥ threshold valid attestations may deliver. Order of checks
    ///      is cheapest-first and every check is a named error so a relayer's staticCall preflight is
    ///      self-explaining.
    function deliver(SpinBridgeMessage.Message calldata m, bytes[] calldata sigs)
        external
        nonReentrant
        whenNotPaused
    {
        // 1. This message is for THIS bridge on THIS chain.
        if (m.dstChainId != block.chainid) revert WrongDestinationChain();
        if (m.dstBridge != address(this)) revert WrongDestinationBridge();
        // 2. It claims to come from the peer we trust for its source chain.
        address peer = peers[m.srcChainId];
        if (peer == address(0) || peer != m.srcBridge) revert UnknownPeer();
        // 3. The token route is registered on THIS side too (attesters can't be tricked into minting
        //    an unrouted token even if the source event were somehow forged).
        if (routes[m.dstToken][m.srcChainId] != m.srcToken) revert UnknownRoute();
        // 4. Sanity.
        if (m.amount == 0) revert ZeroAmount();
        if (m.recipient == address(0)) revert ZeroAddress();
        // 5. Replay.
        bytes32 opId = m.opId();
        if (delivered[opId]) revert AlreadyDelivered();
        // 6. Quorum bounds.
        uint256 n = sigs.length;
        if (n < threshold) revert InsufficientSignatures();
        if (n > _attesters.length) revert TooManySignatures();
        // 7. M-of-N under the CURRENT epoch and THIS chain's domain. Strictly ascending signer
        //    addresses ⇒ unique signers, zero address rejected, loop bounded by n ≤ MAX_ATTESTERS.
        bytes32 digest = _hashTypedDataV4(m.structHash(attesterEpoch));
        address last = address(0);
        for (uint256 i = 0; i < n; i++) {
            (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, sigs[i]);
            if (err != ECDSA.RecoverError.NoError || signer == address(0)) revert InvalidSignature();
            if (signer <= last) revert SignersNotAscending();
            if (!isAttester[signer]) revert NotAttester(signer);
            last = signer;
        }
        // 8. Effects, then the single interaction: mint within THIS bridge's mint limit.
        delivered[opId] = true;
        IXERC20(m.dstToken).mint(m.recipient, m.amount);
        emit Delivered(opId, m.srcChainId, m.recipient, m.dstToken, m.amount);
    }

    /* ─────────── views ─────────── */

    /// @inheritdoc ISpinBridge
    function hashMessage(SpinBridgeMessage.Message calldata m, uint64 epoch)
        external
        view
        returns (bytes32)
    {
        return _hashTypedDataV4(m.structHash(epoch));
    }

    /// @inheritdoc ISpinBridge
    function opIdOf(uint256 srcChainId, address srcBridge, uint256 nonce) external pure returns (bytes32) {
        return SpinBridgeMessage.opIdOf(srcChainId, srcBridge, nonce);
    }

    function attesters() external view returns (address[] memory) {
        return _attesters;
    }

    function attesterCount() external view returns (uint256) {
        return _attesters.length;
    }

    // solhint-disable-next-line func-name-mixedcase
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /* ─────────── governance ─────────── */

    /// @notice Owner. Give up `powers` (a sum of POWER_ constants) for good. There is no way back.
    /// @dev    After POWER_ATTESTERS is given up the set can never be rotated: a compromised attester
    ///         can then only be answered by pausing, and by the token issuer lowering this bridge's limits.
    function renounce(uint256 powers) external onlyOwner {
        if (powers == 0 || powers & ~ALL_POWERS != 0) revert UnknownPower();
        renounced |= powers;
        emit PowersRenounced(powers, renounced);
    }

    /// @notice Give up ownership. Every power goes with it; nobody can unpause afterwards.
    function renounceOwnership() public override onlyOwner {
        renounced = ALL_POWERS;
        emit PowersRenounced(ALL_POWERS, ALL_POWERS);
        super.renounceOwnership();
    }

    function _requirePower(uint256 power) internal view {
        if (renounced & power != 0) revert PowerRenounced();
    }

    /// @notice Replace the attester set. Bumps the epoch → all outstanding signatures are void.
    function setAttesters(address[] calldata set, uint256 threshold_) external onlyOwner {
        _requirePower(POWER_ATTESTERS);
        _setAttesters(set, threshold_);
    }

    /// @notice Trust `peer` as the SpinBridge on `chainId` (zero to disable that leg).
    function setPeer(uint256 chainId, address peer) external onlyOwner {
        if (chainId == block.chainid) revert SelfPeer();
        if (peer != address(0)) _requirePower(POWER_PEERS); // closing a leg is always allowed
        peers[chainId] = peer;
        emit PeerSet(chainId, peer);
    }

    /// @notice Map `localToken` to `remoteToken` on `remoteChainId` (zero to disable). Register on BOTH sides.
    function setRoute(address localToken, uint256 remoteChainId, address remoteToken) external onlyOwner {
        if (localToken == address(0)) revert ZeroAddress();
        if (remoteToken != address(0)) _requirePower(POWER_ROUTES); // closing a route is always allowed
        routes[localToken][remoteChainId] = remoteToken;
        emit RouteSet(localToken, remoteChainId, remoteToken);
    }

    /// @notice Register the lockbox that wraps a canonical asset into `xToken` on this chain.
    function setLockbox(address xToken, address lockbox) external onlyOwner {
        if (lockbox != address(0)) {
            _requirePower(POWER_LOCKBOXES); // removing a lockbox is always allowed
            if (ISpinLockbox(lockbox).XERC20() != xToken) revert LockboxMismatch();
        }
        lockboxOf[xToken] = lockbox;
        emit LockboxSet(xToken, lockbox);
    }

    /// @notice The fast STOP key. Zero disables the guardian.
    function setGuardian(address guardian_) external onlyOwner {
        _requirePower(POWER_GUARDIAN);
        guardian = guardian_;
        emit GuardianSet(guardian_);
    }

    /// @notice Pause both value paths. Owner OR guardian.
    function pause() external {
        if (msg.sender != owner() && msg.sender != guardian) revert NotGuardian();
        _pause();
    }

    /// @notice Resume. Owner only — a guardian can stop the bridge but never restart it.
    function unpause() external onlyOwner {
        _unpause();
    }

    /* ─────────── internal ─────────── */

    function _setAttesters(address[] memory set, uint256 threshold_) internal {
        uint256 n = set.length;
        if (n > MAX_ATTESTERS) revert TooManyAttesters();
        if (threshold_ == 0 || threshold_ > n) revert InvalidThreshold(); // n == 0 fails here too

        // clear the old set
        uint256 oldLen = _attesters.length;
        for (uint256 i = 0; i < oldLen; i++) {
            isAttester[_attesters[i]] = false;
        }
        delete _attesters;

        for (uint256 i = 0; i < n; i++) {
            address a = set[i];
            if (a == address(0)) revert ZeroAddress();
            if (isAttester[a]) revert DuplicateAttester();
            isAttester[a] = true;
            _attesters.push(a);
        }
        threshold = threshold_;
        attesterEpoch += 1;
        emit AttestersSet(attesterEpoch, set, threshold_);
    }
}
