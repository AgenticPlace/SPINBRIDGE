// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ICustodia} from "../interfaces/ICustodia.sol";
import {IPons} from "../interfaces/IPons.sol";

/// @title Custodia — 1:1 lockbox wrapping canonical token into Pons
/// @notice v1.1.0 — Users must pons.approve(custodia, amount) before withdrawing.
contract Custodia is ICustodia, ReentrancyGuard {
    using SafeERC20 for IERC20;

    string public constant VERSION = "1.1.0";
    address public immutable override pons;
    address public immutable override underlying;
    bool public immutable override isNative;

    constructor(address pons_, address underlying_, bool isNative_) {
        pons = pons_;
        underlying = underlying_;
        isNative = isNative_;
    }

    receive() external payable { depositNative(); }

    function depositNative() public payable override nonReentrant {
        if (!isNative) revert Custodia_NotNative();
        _deposit(msg.sender, msg.value);
    }
    function depositNativeTo(address to) public payable override nonReentrant {
        if (!isNative) revert Custodia_NotNative();
        _deposit(to, msg.value);
    }
    function deposit(uint256 amount) external override nonReentrant {
        if (isNative) revert Custodia_Native();
        IERC20(underlying).safeTransferFrom(msg.sender, address(this), amount);
        _deposit(msg.sender, amount);
    }
    function depositTo(address to, uint256 amount) external override nonReentrant {
        if (isNative) revert Custodia_Native();
        IERC20(underlying).safeTransferFrom(msg.sender, address(this), amount);
        _deposit(to, amount);
    }
    function withdraw(uint256 amount) external override nonReentrant { _withdraw(msg.sender, amount); }
    function withdrawTo(address to, uint256 amount) external override nonReentrant { _withdraw(to, amount); }

    function _deposit(address to, uint256 amount) internal {
        IPons(pons).mint(to, amount);
        emit Iungere(to, amount);
    }
    function _withdraw(address to, uint256 amount) internal {
        IPons(pons).burn(msg.sender, amount);
        if (isNative) {
            (bool ok, ) = payable(to).call{value: amount}("");
            if (!ok) revert Custodia_NativeTransferFailed();
        } else {
            IERC20(underlying).safeTransfer(to, amount);
        }
        emit Solvere(to, amount);
    }
}
