// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {ERC20PermitUpgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC20PermitUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IPons} from "../interfaces/IPons.sol";
import {LimenLibrary} from "../libraries/LimenLibrary.sol";

/// @title Pons — the bridge. xERC20 (EIP-7281) sovereign cross-chain token.
/// @notice v1.1.0 — Ownable2Step prevents ownership loss via wrong-address transfer.
contract Pons is Initializable, ERC20Upgradeable, Ownable2StepUpgradeable, ERC20PermitUpgradeable, IPons {
    using LimenLibrary for IPons.Limen;

    string public constant VERSION = "1.1.0";
    address public pontifex;
    address public override custodia;
    mapping(address => Pontem) internal _pontems;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() { _disableInitializers(); }

    function initialize(string memory name_, string memory symbol_, address pontifex_) public initializer {
        __ERC20_init(name_, symbol_);
        __ERC20Permit_init(name_);
        __Ownable_init(pontifex_);
        __Ownable2Step_init();
        pontifex = pontifex_;
    }

    function mint(address to, uint256 amount) external override {
        _mintWithCaller(msg.sender, to, amount);
    }

    function burn(address from, uint256 amount) external override {
        if (msg.sender != from) { _spendAllowance(from, msg.sender, amount); }
        _burnWithCaller(msg.sender, from, amount);
    }

    function setCustodia(address custodia_) external override {
        if (msg.sender != pontifex) revert Pons_NotPontifex();
        custodia = custodia_;
        emit CustodiaSet(custodia_);
    }

    function setLimens(address pontem, uint256 mintingLimit, uint256 burningLimit) external override onlyOwner {
        _pontems[pontem].minterLimen.changeLimen(mintingLimit);
        _pontems[pontem].burnerLimen.changeLimen(burningLimit);
        emit PontemLimenSet(mintingLimit, burningLimit, pontem);
    }

    /// @dev Pontifex needs one-shot direct transfer during consecration;
    ///      thereafter Ownable2Step governs. transferOwnership from Ownable2Step
    ///      sets pendingOwner; new owner must call acceptOwnership.
    function directTransferOwnership(address newOwner) external {
        if (msg.sender != pontifex) revert Pons_NotPontifex();
        _transferOwnership(newOwner);
    }

    function mintingMaxLimitOf(address p) external view override returns (uint256) { return _pontems[p].minterLimen.maxLimit; }
    function burningMaxLimitOf(address p) external view override returns (uint256) { return _pontems[p].burnerLimen.maxLimit; }
    function mintingCurrentLimitOf(address p) public view override returns (uint256) { return _pontems[p].minterLimen.getCurrentLimit(); }
    function burningCurrentLimitOf(address p) public view override returns (uint256) { return _pontems[p].burnerLimen.getCurrentLimit(); }

    function _mintWithCaller(address caller, address to, uint256 amount) internal {
        if (amount == 0) revert Pons_ZeroValue();
        if (caller != custodia) {
            if (mintingCurrentLimitOf(caller) < amount) revert Pons_LimenExceeded();
            _pontems[caller].minterLimen.useLimen(amount);
        }
        _mint(to, amount);
    }

    function _burnWithCaller(address caller, address from, uint256 amount) internal {
        if (amount == 0) revert Pons_ZeroValue();
        if (caller != custodia) {
            if (burningCurrentLimitOf(caller) < amount) revert Pons_LimenExceeded();
            _pontems[caller].burnerLimen.useLimen(amount);
        }
        _burn(from, amount);
    }
}
