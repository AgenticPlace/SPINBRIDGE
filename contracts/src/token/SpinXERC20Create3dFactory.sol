// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SpinXERC20} from "./SpinXERC20.sol";
import {SpinXERC20Lockbox} from "./SpinXERC20Lockbox.sol";
import {ICreate3d} from "../interfaces/ICreate3d.sol";

interface IDecimals {
    function decimals() external view returns (uint8);
}

/// @title SpinXERC20Create3dFactory — deploys SPINBRIDGE tokens and lockboxes through Create3d.
/// @author Professor Codephreak
/// @notice The second token factory. `SpinXERC20Factory` uses CREATE2, so a token's address depends on
///         every byte of its creation code: the compiler build, the name, the decimals and the factory's
///         own address. This factory uses Create3d, so a token's address is
///
///             f(Create3d, this factory, deployer, salt, symbol, decimals)
///
///         and nothing else. The name, the owner, the seeded limits and the compiler build do not move it.
///
///         What the address still commits to, on purpose:
///         - the deployer (`msg.sender`): nobody else can occupy the address on a chain not yet reached;
///         - the symbol and the decimals: SpinBridge mints on the destination the amount burned on the
///           source, unit for unit, so one address must never be an 18-decimal token on one chain and a
///           12-decimal token on another. A different symbol or decimals is a different address.
///
///         What it does not commit to: the token's code. Create3d does not check what it deploys, so two
///         chains hold the same token only if this factory is the same build on both. Compare this
///         factory's code hash across chains (`deploy/token-deploy.mjs` does) before trusting an address.
///
/// @dev    This factory must itself sit at one address on every chain: deploy it through Create3d from
///         the operator's key (`script/DeployToken.s.sol` does). Create3d is checked by runtime code hash
///         in the constructor, so the factory cannot be pointed at a look-alike.
///
///         Lockbox rules are those of `SpinXERC20Factory` (token owner only; the token accepts a lockbox
///         once), and two more: the canonical asset must exist on this chain, and its decimals must equal
///         the token's, because the lockbox mints base units 1:1.
contract SpinXERC20Create3dFactory {
    /// @notice Runtime code hash of the canonical Create3d (`contracts/artifacts/create3d/Create3d.json`).
    bytes32 public constant CREATE3D_RUNTIME_HASH =
        0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7;

    bytes32 internal constant TOKEN_TAG = keccak256("spinbridge.create3d.token");
    bytes32 internal constant LOCKBOX_TAG = keccak256("spinbridge.create3d.lockbox");

    /// @notice The Create3d this factory deploys through.
    ICreate3d public immutable CREATE3D;

    event XERC20Deployed(
        address indexed token, string symbol, uint8 decimals, bytes32 salt, address indexed deployer
    );
    event LockboxDeployed(address indexed lockbox, address indexed token, address baseToken);

    error NotCreate3d();
    error LengthMismatch();
    error InvalidOwner();
    error NotTokenOwner();
    error NoCanonical();
    error DecimalsMismatch();

    /// @param create3d_ The Create3d factory on this chain. Its runtime code hash must be the canonical one.
    constructor(address create3d_) {
        if (create3d_.codehash != CREATE3D_RUNTIME_HASH) revert NotCreate3d();
        CREATE3D = ICreate3d(create3d_);
    }

    /// @notice Deploy a token for (msg.sender, salt, symbol, decimals), seed bridge limits, hand it to `owner`.
    /// @param name       ERC-20 name. Not part of the address.
    /// @param symbol     ERC-20 symbol. Part of the address.
    /// @param decimals_  ERC-20 decimals: the canonical asset's when the token wraps one. Part of the address.
    /// @param salt       The caller's salt. Part of the address.
    /// @param owner      Who owns the token and sets bridge limits afterwards. Not part of the address.
    /// @param bridges    Bridges to seed with limits before ownership is handed over.
    /// @param mintLimits Per-day mint limit for each bridge.
    /// @param burnLimits Per-day burn limit for each bridge.
    function deployXERC20(
        string memory name,
        string memory symbol,
        uint8 decimals_,
        bytes32 salt,
        address owner,
        address[] memory bridges,
        uint256[] memory mintLimits,
        uint256[] memory burnLimits
    ) external returns (address token) {
        if (bridges.length != mintLimits.length || bridges.length != burnLimits.length) {
            revert LengthMismatch();
        }
        // The factory can never call setLimits again, so a factory-owned token would have a frozen
        // bridge policy; the zero address would revert inside Ownable.
        if (owner == address(0) || owner == address(this)) revert InvalidOwner();

        token = CREATE3D.deploy(
            _tokenSalt(msg.sender, salt, symbol, decimals_),
            abi.encodePacked(
                type(SpinXERC20).creationCode, abi.encode(name, symbol, decimals_, address(this))
            )
        );

        SpinXERC20 xerc20 = SpinXERC20(token);
        for (uint256 i = 0; i < bridges.length; i++) {
            xerc20.setLimits(bridges[i], mintLimits[i], burnLimits[i]);
        }
        xerc20.transferOwnership(owner);

        emit XERC20Deployed(token, symbol, decimals_, salt, msg.sender);
    }

    /// @notice Deploy the lockbox of `token` over `baseToken` and register it. Token owner only, once.
    /// @dev    Only on the chain where the canonical asset lives. `token` must come from this factory:
    ///         a token of another factory refuses `setLockbox` and the whole call reverts.
    function deployLockbox(address token, address baseToken, bytes32 salt)
        external
        returns (address lockbox)
    {
        if (msg.sender != SpinXERC20(token).owner()) revert NotTokenOwner();
        if (baseToken.code.length == 0) revert NoCanonical();
        if (IDecimals(baseToken).decimals() != SpinXERC20(token).decimals()) revert DecimalsMismatch();

        lockbox = CREATE3D.deploy(
            _lockboxSalt(token, baseToken, salt),
            abi.encodePacked(type(SpinXERC20Lockbox).creationCode, abi.encode(token, baseToken))
        );

        SpinXERC20(token).setLockbox(lockbox);
        emit LockboxDeployed(lockbox, token, baseToken);
    }

    /// @notice The address `deployer` gets for (salt, symbol, decimals). The same on every chain.
    function computeXERC20Address(address deployer, string memory symbol, uint8 decimals_, bytes32 salt)
        external
        view
        returns (address)
    {
        return CREATE3D.addressOf(address(this), _tokenSalt(deployer, salt, symbol, decimals_));
    }

    /// @notice The lockbox address for (token, baseToken, salt).
    function computeLockboxAddress(address token, address baseToken, bytes32 salt)
        external
        view
        returns (address)
    {
        return CREATE3D.addressOf(address(this), _lockboxSalt(token, baseToken, salt));
    }

    function _tokenSalt(address deployer, bytes32 salt, string memory symbol, uint8 decimals_)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(TOKEN_TAG, deployer, salt, keccak256(bytes(symbol)), decimals_));
    }

    function _lockboxSalt(address token, address baseToken, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encode(LOCKBOX_TAG, salt, token, baseToken));
    }
}
