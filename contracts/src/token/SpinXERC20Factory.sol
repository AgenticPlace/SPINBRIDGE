// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SpinXERC20} from "./SpinXERC20.sol";
import {SpinXERC20Lockbox} from "./SpinXERC20Lockbox.sol";

/// @title SpinXERC20Factory — deterministic, same-address-multichain deployer.
/// @author Ported from SPINTRADE `SpintradeXERC20Factory` (Professor Codephreak, MIT) with two
///         hardenings (see the dev note below).
///
/// @notice Deploys sovereign tokens (and their lockboxes) with CREATE2 so a token lands at the
///         **same address on every chain** given the same deployer, salt and init parameters.
///         Sovereignty across chains only means anything if the token is literally the same address
///         everywhere; that is what lets one bridge config and one integration cover all of them.
///
/// @dev    Same-address-multichain requires this factory to itself sit at the same address on each
///         chain (deployed through the keyless CREATE2 deployer, Nick's factory). Given that, the
///         token address is a pure function of (factory, deployer, salt, symbol, name) and is
///         identical everywhere.
///
///         Full technical notes, the address formula and the audit history: `SpinXERC20Factory.md`.
///
///         Hardening vs the SPINTRADE source (now also applied upstream):
///         1. The CREATE2 salt is namespaced by `msg.sender`. The token initcode does NOT include
///            `owner`, so with a caller-independent salt anyone could pre-deploy "our" token address
///            on a chain we have not reached yet with THEMSELVES as owner (and set bridge limits).
///            Binding the salt to the deployer makes an address claimable only by the deployer key.
///         2. `deployLockbox` is restricted to the token owner, and the token accepts a lockbox once.
///            Otherwise anyone could register a lockbox over a worthless base token and mint the
///            xERC20 without limit (Qubit class).
///         3. `owner` must be a real owner: zero and the factory itself (which can never call
///            `setLimits`, freezing the token's bridge policy forever) are rejected up front.
contract SpinXERC20Factory {
    event XERC20Deployed(address indexed token, string symbol, bytes32 salt, address indexed deployer);
    event LockboxDeployed(address indexed lockbox, address indexed token, address baseToken);

    error LengthMismatch();
    error InvalidOwner();
    error NotTokenOwner();

    /// @notice Deploy a sovereign token, optionally seeding per-bridge limits and owner.
    /// @param name       ERC20 name (part of the initcode ⇒ part of the address).
    /// @param symbol     ERC20 symbol (part of the initcode AND of the salt namespace).
    /// @param decimals_  ERC20 decimals — equal to the canonical asset's when wrapping one (12 for wAR).
    /// @param salt       CREATE2 salt — same deployer + salt + params ⇒ same address every chain.
    /// @param owner      Address that will own the token (sets bridge limits).
    /// @param bridges    Bridges to seed with limits (parallel to the limit arrays).
    /// @param mintLimits Per-bridge minting limits.
    /// @param burnLimits Per-bridge burning limits.
    function deployXERC20(
        string memory name,
        string memory symbol,
        uint8 decimals_,
        bytes32 salt,
        address owner,
        address[] memory bridges,
        uint256[] memory mintLimits,
        uint256[] memory burnLimits
    ) public returns (address token) {
        if (bridges.length != mintLimits.length || bridges.length != burnLimits.length) {
            revert LengthMismatch();
        }
        // The factory can never call setLimits, so a factory-owned token would have a frozen bridge
        // policy forever; zero would revert inside Ownable anyway — reject both up front.
        if (owner == address(0) || owner == address(this)) revert InvalidOwner();

        bytes32 fullSalt = _tokenSalt(msg.sender, salt, symbol);
        SpinXERC20 xerc20 = new SpinXERC20{salt: fullSalt}(name, symbol, decimals_, address(this));
        token = address(xerc20);

        for (uint256 i = 0; i < bridges.length; i++) {
            xerc20.setLimits(bridges[i], mintLimits[i], burnLimits[i]);
        }

        // Hand ownership to the intended owner; the factory keeps only the lockbox-setting power
        // (FACTORY is immutable in the token) and exercises it only on the owner's instruction.
        xerc20.transferOwnership(owner);

        emit XERC20Deployed(token, symbol, salt, msg.sender);
    }

    /// @notice Deploy a lockbox for `token` over `baseToken`, and register it. Token-owner only.
    /// @dev    Only meaningful on the chain where `baseToken` (the canonical asset) actually exists.
    ///         The factory must be the token's FACTORY; the token accepts a lockbox exactly once.
    function deployLockbox(address token, address baseToken, bytes32 salt)
        external
        returns (address lockbox)
    {
        if (msg.sender != SpinXERC20(token).owner()) revert NotTokenOwner();

        bytes32 fullSalt = keccak256(abi.encodePacked(salt, token, baseToken));
        SpinXERC20Lockbox box = new SpinXERC20Lockbox{salt: fullSalt}(token, baseToken);
        lockbox = address(box);

        SpinXERC20(token).setLockbox(lockbox);
        emit LockboxDeployed(lockbox, token, baseToken);
    }

    /// @notice Predict the token address for (deployer, salt, params) before deploying.
    function computeXERC20Address(
        address deployer,
        string memory name,
        string memory symbol,
        uint8 decimals_,
        bytes32 salt
    ) external view returns (address) {
        bytes32 fullSalt = _tokenSalt(deployer, salt, symbol);
        bytes32 initCodeHash = keccak256(
            abi.encodePacked(
                type(SpinXERC20).creationCode, abi.encode(name, symbol, decimals_, address(this))
            )
        );
        return address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), fullSalt, initCodeHash))))
        );
    }

    /// @notice Predict the lockbox address for (token, baseToken, salt).
    function computeLockboxAddress(address token, address baseToken, bytes32 salt)
        external
        view
        returns (address)
    {
        bytes32 fullSalt = keccak256(abi.encodePacked(salt, token, baseToken));
        bytes32 initCodeHash =
            keccak256(abi.encodePacked(type(SpinXERC20Lockbox).creationCode, abi.encode(token, baseToken)));
        return address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), fullSalt, initCodeHash))))
        );
    }

    function _tokenSalt(address deployer, bytes32 salt, string memory symbol)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encodePacked(deployer, salt, symbol));
    }
}
