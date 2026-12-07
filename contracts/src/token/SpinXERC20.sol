// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {IXERC20} from "../interfaces/IXERC20.sol";

/// @title SpinXERC20 — SPINBRIDGE's sovereign bridged token (xERC20 / EIP-7281).
/// @author Ported from SPINTRADE `SpintradeXERC20` (Professor Codephreak, MIT); adopted as the
///         SPINBRIDGE token layer with one hardening: the lockbox can be set exactly once.
///
/// @notice Each bridge is granted an independent, rate-limited mint and burn allowance. A limit
///         refills linearly over `_DURATION` (1 day), so a compromised or misbehaving bridge can
///         drain at most its own limit per day — the blast radius of a bridge failure is bounded
///         and per-bridge, which is the entire reason to run xERC20 instead of a mint-anything
///         bridge token.
///
///         Same address, every chain. The token is deployed at an identical address across the
///         rail via the CREATE2 factory (which itself sits at one address everywhere).
///         Sovereignty means the *same* token everywhere, with *its own* bridge limits, not a
///         wrapper minted by whoever holds a bridge key.
///
/// @dev    Rate-limit math: linear refill, per-bridge minter/burner params, lockbox bypass, and the
///         `type(uint256).max / 2` limit ceiling. The lockbox (set once by the factory) mints/burns
///         1:1 against a locked canonical ERC20 with no rate limit — the "canonical liquidity" leg.
contract SpinXERC20 is ERC20, ERC20Permit, Ownable, IXERC20 {
    /// @notice Limits refill fully over this window.
    uint256 private constant _DURATION = 1 days;

    /// @notice The factory that deployed this token; the only address that may set the lockbox.
    address public immutable FACTORY;

    /// @notice Token decimals — MUST equal the canonical asset's decimals when this token wraps one
    ///         (the lockbox mints base units 1:1), e.g. 12 for wAR, 6 for USDC, 18 for SCIEN·TIFIC.
    uint8 private immutable _DECIMALS;

    /// @notice The lockbox: mints/burns 1:1 against locked collateral, no rate limit. Set once.
    address public lockbox;

    struct RateLimitParameters {
        uint256 timestamp;
        uint256 ratePerSecond;
        uint256 maxLimit;
        uint256 currentLimit;
    }

    struct Bridge {
        RateLimitParameters minterParams;
        RateLimitParameters burnerParams;
    }

    /// @notice Per-bridge mint/burn rate-limit state.
    mapping(address => Bridge) public bridges;

    /// @notice True once the owner has given up raising limits (`renounceLimitRaises`). Never false again.
    bool public limitRaisesRenounced;

    constructor(string memory name_, string memory symbol_, uint8 decimals_, address factory_)
        ERC20(name_, symbol_)
        ERC20Permit(name_)
        Ownable(factory_)
    {
        FACTORY = factory_;
        _DECIMALS = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _DECIMALS;
    }

    /* ─────────── configuration ─────────── */

    /// @dev Factory-only and ONCE. A re-settable lockbox would let a later caller point the token
    ///      at a lockbox over a worthless asset and mint unlimited supply (the Qubit class).
    function setLockbox(address lockbox_) external {
        if (msg.sender != FACTORY) revert IXERC20_NotFactory();
        if (lockbox != address(0)) revert IXERC20_LockboxAlreadySet();
        lockbox = lockbox_;
        emit LockboxSet(lockbox_);
    }

    /// @notice Owner. Give up, for good, the power to raise any bridge's limits or to admit a new bridge.
    ///         Lowering stays, so the issuer can still cut a bridge off. There is no way back.
    function renounceLimitRaises() external onlyOwner {
        limitRaisesRenounced = true;
        emit LimitRaisesRenounced();
    }

    function setLimits(address bridge, uint256 mintingLimit, uint256 burningLimit) external onlyOwner {
        if (
            limitRaisesRenounced
                && (mintingLimit > mintingMaxLimitOf(bridge) || burningLimit > burningMaxLimitOf(bridge))
        ) revert IXERC20_LimitRaisesRenounced();
        if (mintingLimit > (type(uint256).max / 2) || burningLimit > (type(uint256).max / 2)) {
            revert IXERC20_LimitsTooHigh();
        }
        _changeMinterLimit(bridge, mintingLimit);
        _changeBurnerLimit(bridge, burningLimit);
        emit BridgeLimitsSet(mintingLimit, burningLimit, bridge);
    }

    /* ─────────── mint / burn (rate-limited unless lockbox) ─────────── */

    function mint(address user, uint256 amount) external {
        _mintWithCaller(msg.sender, user, amount);
    }

    function burn(address user, uint256 amount) external {
        if (msg.sender != user) {
            _spendAllowance(user, msg.sender, amount);
        }
        _burnWithCaller(msg.sender, user, amount);
    }

    /* ─────────── limit views ─────────── */

    function mintingMaxLimitOf(address bridge) public view returns (uint256) {
        return bridges[bridge].minterParams.maxLimit;
    }

    function burningMaxLimitOf(address bridge) public view returns (uint256) {
        return bridges[bridge].burnerParams.maxLimit;
    }

    function mintingCurrentLimitOf(address bridge) public view returns (uint256) {
        return _getCurrentLimit(
            bridges[bridge].minterParams.currentLimit,
            bridges[bridge].minterParams.maxLimit,
            bridges[bridge].minterParams.timestamp,
            bridges[bridge].minterParams.ratePerSecond
        );
    }

    function burningCurrentLimitOf(address bridge) public view returns (uint256) {
        return _getCurrentLimit(
            bridges[bridge].burnerParams.currentLimit,
            bridges[bridge].burnerParams.maxLimit,
            bridges[bridge].burnerParams.timestamp,
            bridges[bridge].burnerParams.ratePerSecond
        );
    }

    /* ─────────── internal: consume + change limits ─────────── */

    function _mintWithCaller(address caller, address user, uint256 amount) internal {
        if (caller != lockbox) {
            uint256 currentLimit = mintingCurrentLimitOf(caller);
            if (currentLimit < amount) revert IXERC20_NotHighEnoughLimits();
            _useMinterLimits(caller, amount);
        }
        _mint(user, amount);
    }

    function _burnWithCaller(address caller, address user, uint256 amount) internal {
        if (caller != lockbox) {
            uint256 currentLimit = burningCurrentLimitOf(caller);
            if (currentLimit < amount) revert IXERC20_NotHighEnoughLimits();
            _useBurnerLimits(caller, amount);
        }
        _burn(user, amount);
    }

    function _useMinterLimits(address bridge, uint256 change) internal {
        uint256 currentLimit = mintingCurrentLimitOf(bridge);
        bridges[bridge].minterParams.timestamp = block.timestamp;
        bridges[bridge].minterParams.currentLimit = currentLimit - change;
    }

    function _useBurnerLimits(address bridge, uint256 change) internal {
        uint256 currentLimit = burningCurrentLimitOf(bridge);
        bridges[bridge].burnerParams.timestamp = block.timestamp;
        bridges[bridge].burnerParams.currentLimit = currentLimit - change;
    }

    function _changeMinterLimit(address bridge, uint256 limit) internal {
        uint256 oldLimit = bridges[bridge].minterParams.maxLimit;
        uint256 currentLimit = mintingCurrentLimitOf(bridge);
        bridges[bridge].minterParams.maxLimit = limit;
        bridges[bridge].minterParams.currentLimit = _calculateNewCurrentLimit(limit, oldLimit, currentLimit);
        bridges[bridge].minterParams.ratePerSecond = limit / _DURATION;
        bridges[bridge].minterParams.timestamp = block.timestamp;
    }

    function _changeBurnerLimit(address bridge, uint256 limit) internal {
        uint256 oldLimit = bridges[bridge].burnerParams.maxLimit;
        uint256 currentLimit = burningCurrentLimitOf(bridge);
        bridges[bridge].burnerParams.maxLimit = limit;
        bridges[bridge].burnerParams.currentLimit = _calculateNewCurrentLimit(limit, oldLimit, currentLimit);
        bridges[bridge].burnerParams.ratePerSecond = limit / _DURATION;
        bridges[bridge].burnerParams.timestamp = block.timestamp;
    }

    function _calculateNewCurrentLimit(uint256 limit, uint256 oldLimit, uint256 currentLimit)
        internal
        pure
        returns (uint256 newCurrentLimit)
    {
        uint256 difference;
        if (oldLimit > limit) {
            difference = oldLimit - limit;
            newCurrentLimit = currentLimit > difference ? currentLimit - difference : 0;
        } else {
            difference = limit - oldLimit;
            newCurrentLimit = currentLimit + difference;
        }
    }

    function _getCurrentLimit(
        uint256 currentLimit,
        uint256 maxLimit,
        uint256 timestamp,
        uint256 ratePerSecond
    ) internal view returns (uint256 limit) {
        limit = currentLimit;
        if (currentLimit == maxLimit) {
            return limit;
        } else if (timestamp + _DURATION <= block.timestamp) {
            limit = maxLimit;
        } else if (timestamp + _DURATION > block.timestamp) {
            uint256 timePassed = block.timestamp - timestamp;
            uint256 calculatedLimit = currentLimit + (timePassed * ratePerSecond);
            limit = calculatedLimit > maxLimit ? maxLimit : calculatedLimit;
        }
    }
}
