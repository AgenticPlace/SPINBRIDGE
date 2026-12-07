// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {CurrencySettler} from "@openzeppelin/uniswap-hooks/src/utils/CurrencySettler.sol";

/// @title  HolderSwapRouter: a minimal exact-input ERC-20 swap router that names its caller.
/// @notice `msgSender()` is the caller of the swap in progress (the v4-periphery IMsgSender convention), so
///         AgentHolderFeeHook can judge the real swapper. Deploy it before the hook and pass its address in
///         `Config.trustedRouters`.
/// @dev    The caller always pays and always receives: there is no payer or recipient argument, so a caller
///         spends only its own approved tokens. ERC-20 pools only: a native currency0 is refused.
///         One swap at a time. `msgSender()` is address(0) outside a swap.
contract HolderSwapRouter is IUnlockCallback {
    using CurrencySettler for Currency;

    IPoolManager public immutable poolManager;

    /// @dev The caller of the swap in progress, address(0) otherwise. Also the reentrancy lock.
    address private _swapper;

    error NotPoolManager();
    error Reentrant();
    error NativeCurrencyUnsupported();
    error DeadlinePassed(uint256 deadline);
    error ZeroAmount();
    error UnexpectedDelta(int128 deltaIn, int128 deltaOut);
    error InsufficientOutput(uint256 amountOut, uint256 minAmountOut);

    constructor(IPoolManager poolManager_) {
        poolManager = poolManager_;
    }

    /// @notice The caller of the swap in progress (IMsgSender). address(0) between swaps.
    function msgSender() external view returns (address) {
        return _swapper;
    }

    /// @notice Swap exactly `amountIn` of the input currency for at least `minAmountOut` of the other.
    /// @dev    Approve this router for `amountIn` of the input token first.
    function swapExactIn(
        PoolKey calldata key,
        bool zeroForOne,
        uint128 amountIn,
        uint128 minAmountOut,
        uint160 sqrtPriceLimitX96,
        uint256 deadline,
        bytes calldata hookData
    ) external returns (uint256 amountOut) {
        if (block.timestamp > deadline) revert DeadlinePassed(deadline);
        if (_swapper != address(0)) revert Reentrant();
        if (amountIn == 0) revert ZeroAmount();
        // Currencies are sorted, so a native currency can only be currency0.
        if (key.currency0.isAddressZero()) revert NativeCurrencyUnsupported();

        _swapper = msg.sender;
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: -int256(uint256(amountIn)),
            sqrtPriceLimitX96: sqrtPriceLimitX96
        });
        amountOut = abi.decode(poolManager.unlock(abi.encode(msg.sender, key, params, hookData)), (uint256));
        _swapper = address(0);

        if (amountOut < minAmountOut) revert InsufficientOutput(amountOut, minAmountOut);
    }

    /// @dev Only the PoolManager calls this, and only inside an unlock this router opened.
    ///      So `payer` is the `msg.sender` of swapExactIn.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (address payer, PoolKey memory key, SwapParams memory params, bytes memory hookData) =
            abi.decode(data, (address, PoolKey, SwapParams, bytes));

        BalanceDelta delta = poolManager.swap(key, params, hookData);
        return abi.encode(_settleAndTake(payer, key, params.zeroForOne, delta));
    }

    /// @dev Pays the input owed from `payer` and sends the output to `payer`.
    function _settleAndTake(address payer, PoolKey memory key, bool zeroForOne, BalanceDelta delta)
        private
        returns (uint256 amountOut)
    {
        (Currency currencyIn, Currency currencyOut) =
            zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        (int128 deltaIn, int128 deltaOut) =
            zeroForOne ? (delta.amount0(), delta.amount1()) : (delta.amount1(), delta.amount0());
        if (deltaIn > 0 || deltaOut < 0) revert UnexpectedDelta(deltaIn, deltaOut);

        amountOut = uint256(uint128(deltaOut));
        currencyIn.settle(poolManager, payer, uint256(uint128(-deltaIn)), false);
        currencyOut.take(poolManager, payer, amountOut, false);
    }
}
