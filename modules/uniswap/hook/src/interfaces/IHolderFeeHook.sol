// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title  IHolderFeeHook: what another contract, a router or an SDK reads from a HolderFeeHook.
/// @notice No Uniswap import: a project can use this file alone.
/// @author Professor Codephreak
interface IHolderFeeHook {
    /// @notice One recognised holding: `minBalance` or more of `token` earns `fee`.
    /// @param token      A contract that answers `balanceOf(address)`: an ERC-20 or an ERC-721.
    /// @param minBalance The least balance that counts, in the token's base units. At least 1.
    /// @param fee        The swap fee that holding earns, in hundredths of a bip. At most the base fee.
    struct Holding {
        address token;
        uint256 minBalance;
        uint24 fee;
    }

    error FeeTooLarge(uint24 fee);
    error HoldingFeeAboveBaseFee(uint256 index, uint24 fee, uint24 baseFee);
    error NoHoldings();
    error TooManyHoldings(uint256 count);
    error ZeroHoldingToken(uint256 index);
    error ZeroMinBalance(uint256 index);
    error AccountConfigIncomplete();
    error TooManyRouters(uint256 count);
    error ZeroRouter();

    /// @notice The fee everyone pays, in hundredths of a bip (1618 = 0.1618%).
    function baseFee() external view returns (uint24);

    /// @notice How many holdings are recognised (1 to 4).
    function holdingCount() external view returns (uint256);

    /// @notice Holding `index`, in the order given at deploy.
    function holding(uint256 index) external view returns (Holding memory);

    /// @notice The fee a swap by `swapper` pays: the lowest fee among the holdings it meets, or the base fee.
    function feeForSwapper(address swapper) external view returns (uint24);

    /// @notice Whether `account` meets at least one holding.
    function isHolder(address account) external view returns (bool);

    /// @notice Whether `account` meets holding `index`.
    function meets(uint256 index, address account) external view returns (bool);

    /// @notice The address judged for a swap whose PoolManager caller is `sender`.
    function resolveSwapper(address sender) external view returns (address);

    /// @notice Whether `router` is one whose `msgSender()` the hook believes.
    function isTrustedRouter(address router) external view returns (bool);
}
