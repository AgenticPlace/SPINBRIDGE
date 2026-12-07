// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IXERC20 — the xERC20 / EIP-7281 sovereign-bridged-token interface.
/// @notice A token that grants EACH bridge its own rate-limited mint/burn allowance instead of
///         trusting one canonical bridge. Ported from SPINTRADE (`SpintradeXERC20`, MIT) and adopted
///         whole as SPINBRIDGE's token layer: a compromised bridge can drain at most its own limit
///         per day, and the token issuer — not the bridge — decides which bridges exist.
interface IXERC20 {
    event LockboxSet(address lockbox);
    event BridgeLimitsSet(uint256 mintingLimit, uint256 burningLimit, address indexed bridge);
    event LimitRaisesRenounced();

    error IXERC20_NotHighEnoughLimits();
    error IXERC20_LimitsTooHigh();
    error IXERC20_NotFactory();
    error IXERC20_LockboxAlreadySet();
    error IXERC20_LimitRaisesRenounced();

    /// @notice Set the lockbox that may mint/burn without a rate limit. Factory-only, ONCE.
    function setLockbox(address lockbox) external;

    /// @notice Set a bridge's minting and burning limits. Owner-only.
    function setLimits(address bridge, uint256 mintingLimit, uint256 burningLimit) external;

    /// @notice Mint `amount` to `user`, consuming the caller-bridge's mint limit.
    function mint(address user, uint256 amount) external;

    /// @notice Burn `amount` from `user`, consuming the caller-bridge's burn limit
    ///         (spends `user`'s allowance to the caller when caller != user).
    function burn(address user, uint256 amount) external;

    function lockbox() external view returns (address);
    function mintingMaxLimitOf(address bridge) external view returns (uint256 limit);
    function burningMaxLimitOf(address bridge) external view returns (uint256 limit);
    function mintingCurrentLimitOf(address bridge) external view returns (uint256 limit);
    function burningCurrentLimitOf(address bridge) external view returns (uint256 limit);
}
