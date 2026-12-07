// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IOmnipons} from "../interfaces/IOmnipons.sol";
import {IPons} from "../interfaces/IPons.sol";
import {IPontem} from "../interfaces/IPontem.sol";
import {ITroll} from "../interfaces/ITroll.sol";

/// @title Omnipons — multi-bridge router with Sigillum trust tiers
/// @notice v1.1.0 — Ownable2Step; exact toll math via order.bridgeFee
contract Omnipons is IOmnipons, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    string public constant VERSION = "1.1.0";

    mapping(bytes32 => PontemRegistration) public pontems;
    bytes32[] public pontemIds;
    mapping(address => mapping(uint64 => bytes32)) public preferredPontem;
    ITroll public troll;

    event TrollSet(address indexed previous, address indexed current);

    constructor(address initialOwner) Ownable(initialOwner) {}

    function setTroll(address troll_) external onlyOwner {
        emit TrollSet(address(troll), troll_);
        troll = ITroll(troll_);
    }

    /// @dev msg.value MUST equal order.bridgeFee + troll.quaerere(order.bridgeFee).
    function transire(TransitOrder calldata order) external payable override nonReentrant {
        if (block.timestamp > order.deadline) revert Omnipons_DeadlineExpired();

        bytes32 chosenId = order.pontemId;
        if (chosenId == bytes32(0)) {
            chosenId = eligePontem(order.pons, order.destinationChainId, order.amount, order.maxSigillumTier);
        }

        PontemRegistration memory reg = pontems[chosenId];
        if (reg.pontem == address(0) || !reg.active) revert Omnipons_PontemNotRegistered();
        if (uint8(reg.sigillumTier) > order.maxSigillumTier) revert Omnipons_PontemNotRegistered();

        if (IPons(order.pons).burningCurrentLimitOf(reg.pontem) < order.amount) revert Omnipons_LimenInsufficient();

        uint256 toll = address(troll) != address(0) ? troll.quaerere(order.bridgeFee) : 0;
        require(msg.value == order.bridgeFee + toll, "Omnipons: msg.value mismatch");
        if (toll > 0) troll.exigere{value: toll}(order.bridgeFee);

        IERC20(order.pons).safeTransferFrom(msg.sender, address(this), order.amount);
        IERC20(order.pons).forceApprove(reg.pontem, order.amount);

        IPontem(reg.pontem).transire{value: order.bridgeFee}(uint32(order.destinationChainId), order.destinationAddress, order.amount);

        emit Transitus(msg.sender, order.pons, chosenId, order.destinationChainId, order.destinationAddress, order.amount);
    }

    function quoteTotalCost(uint256 bridgeFee) external view returns (uint256 total, uint256 toll) {
        if (address(troll) != address(0)) toll = troll.quaerere(bridgeFee);
        total = bridgeFee + toll;
    }

    function eligePontem(address ponsAddr, uint64 destChain, uint256 amount, uint8 maxTier) public view override returns (bytes32 chosenId) {
        bytes32 preferred = preferredPontem[ponsAddr][destChain];
        if (preferred != bytes32(0)) {
            PontemRegistration memory r = pontems[preferred];
            if (r.active && uint8(r.sigillumTier) <= maxTier && IPons(ponsAddr).burningCurrentLimitOf(r.pontem) >= amount) return preferred;
        }
        uint8 bestTier = type(uint8).max;
        for (uint256 i = 0; i < pontemIds.length; i++) {
            PontemRegistration memory r = pontems[pontemIds[i]];
            if (!r.active || uint8(r.sigillumTier) > maxTier || uint8(r.sigillumTier) >= bestTier) continue;
            if (IPons(ponsAddr).burningCurrentLimitOf(r.pontem) < amount) continue;
            bestTier = uint8(r.sigillumTier);
            chosenId = pontemIds[i];
        }
        if (chosenId == bytes32(0)) revert Omnipons_DestinationUnreachable();
    }

    function registrarePontem(bytes32 pontemId, address pontem, SigillumTier sigillumTier) external override onlyOwner {
        if (pontems[pontemId].pontem == address(0)) pontemIds.push(pontemId);
        pontems[pontemId] = PontemRegistration({pontem: pontem, sigillumTier: sigillumTier, active: true});
        emit PontemRegistered(pontemId, pontem, uint8(sigillumTier));
    }
    function revocarePontem(bytes32 pontemId) external override onlyOwner { pontems[pontemId].active = false; }
    function setPreferredPontem(address ponsAddr, uint64 destChain, bytes32 pontemId) external onlyOwner { preferredPontem[ponsAddr][destChain] = pontemId; }
    function pontemCount() external view returns (uint256) { return pontemIds.length; }
}
