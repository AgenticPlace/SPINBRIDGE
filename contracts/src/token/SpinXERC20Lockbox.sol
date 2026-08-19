// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IXERC20} from "../interfaces/IXERC20.sol";

/// @title SpinXERC20Lockbox — 1:1 wrapper of a canonical ERC20 into an xERC20.
/// @author Ported from SPINTRADE `SpintradeXERC20Lockbox` (Professor Codephreak, MIT).
///
/// @notice The "canonical liquidity" leg of the sovereign token. On the chain where the real asset
///         lives (SCIEN·TIFIC on Ethereum, USDC on Base, …) the lockbox holds the real ERC20 and
///         mints an equal amount of the xERC20 against it; burning the xERC20 releases the locked
///         asset. Because the lockbox is the xERC20's registered lockbox, its mint/burn bypasses
///         per-bridge rate limits — it is fully collateralized by definition, so it needs no limit.
///
/// @dev    A holder who deposits N canonical tokens can withdraw exactly N; the xERC20 supply backed
///         by this lockbox always equals the tokens it holds. Fee-on-transfer collateral is measured
///         by delta so the lockbox never mints more xERC20 than it actually received.
contract SpinXERC20Lockbox is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice The sovereign token this lockbox mints/burns.
    IXERC20 public immutable XERC20;

    /// @notice The canonical ERC20 held as 1:1 collateral.
    IERC20 public immutable ERC20;

    event Deposit(address indexed sender, address indexed to, uint256 amount);
    event Withdraw(address indexed sender, address indexed to, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();

    constructor(address xerc20, address erc20) {
        if (xerc20 == address(0) || erc20 == address(0)) revert ZeroAddress();
        XERC20 = IXERC20(xerc20);
        ERC20 = IERC20(erc20);
    }

    /// @notice Lock `amount` of the canonical ERC20; receive `amount` xERC20.
    function deposit(uint256 amount) external nonReentrant {
        _deposit(msg.sender, amount);
    }

    /// @notice Lock `amount` and mint the xERC20 to `to`.
    function depositTo(address to, uint256 amount) external nonReentrant {
        _deposit(to, amount);
    }

    /// @notice Burn `amount` xERC20 (needs the caller's xERC20 allowance to this lockbox);
    ///         release `amount` of the canonical ERC20.
    function withdraw(uint256 amount) external nonReentrant {
        _withdraw(msg.sender, amount);
    }

    /// @notice Burn `amount` xERC20 and send the released canonical ERC20 to `to`.
    function withdrawTo(address to, uint256 amount) external nonReentrant {
        _withdraw(to, amount);
    }

    function _deposit(address to, uint256 amount) internal {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        uint256 before = ERC20.balanceOf(address(this));
        ERC20.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = ERC20.balanceOf(address(this)) - before;

        XERC20.mint(to, received);
        emit Deposit(msg.sender, to, received);
    }

    function _withdraw(address to, uint256 amount) internal {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        XERC20.burn(msg.sender, amount);
        ERC20.safeTransfer(to, amount);
        emit Withdraw(msg.sender, to, amount);
    }
}
