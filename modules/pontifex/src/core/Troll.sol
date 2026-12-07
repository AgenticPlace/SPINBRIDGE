// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ITroll} from "../interfaces/ITroll.sol";

/// @title Troll — the troll under the bridge
/// @notice v1.1.0 — toll = max(phi-positional, flatMinimum), capped at baseCost
/// @dev flatMinimum defeats trailing-zeros manipulation: a user who appends a
///      non-zero least-significant digit to dodge the phi formula still pays
///      at least flatMinimum. Set flatMinimum to a chain-appropriate value
///      (e.g. 1e12 wei on Ethereum ~ $0.003).
contract Troll is ITroll, Ownable2Step {
    string public constant VERSION = "1.1.0";
    uint256 public constant override AURUM_E18 = 1_618_033_988_749_894_848;
    uint256 public constant ABSOLUTE_MAX_RATE = 3e17; // 30%

    address public override aerarium;
    uint256 public override customRate;
    uint256 public maxCustomRate;   // default 10%
    uint256 public flatMinimum;     // v1.1.0: anti-manipulation floor (default 0)

    constructor(address initialOwner, address initialAerarium) Ownable(initialOwner) {
        if (initialAerarium == address(0)) revert Troll_AerariumZero();
        aerarium = initialAerarium;
        maxCustomRate = 1e17;
        emit AerariumSet(address(0), initialAerarium);
    }

    function quaerere(uint256 baseCost) public view override returns (uint256 toll) {
        if (baseCost == 0) return 0;
        if (customRate != 0) {
            toll = Math.mulDiv(baseCost, customRate, 1e18);
        } else {
            // Positional golden ratio: phi's leading "1" at the lowest
            // non-zero digit of baseCost.
            uint256 tz = _countTrailingZeros(baseCost);
            toll = Math.mulDiv(AURUM_E18, 10 ** tz, 1e18);
        }
        // v1.1.0: enforce anti-manipulation floor
        if (toll < flatMinimum) toll = flatMinimum;
        // v1.0.0: safety cap — toll never exceeds baseCost
        if (toll > baseCost) toll = baseCost;
    }

    function quaerereRoute(uint256[] calldata baseCosts) external view override returns (uint256[] memory tolls) {
        tolls = new uint256[](baseCosts.length);
        for (uint256 i = 0; i < baseCosts.length; i++) tolls[i] = quaerere(baseCosts[i]);
    }

    function exigere(uint256 baseCost) external payable override {
        uint256 toll = quaerere(baseCost);
        require(msg.value == toll, "Troll: msg.value != toll");
        if (toll > 0) {
            (bool ok, ) = payable(aerarium).call{value: toll}("");
            if (!ok) revert Troll_NativeTransferFailed();
        }
        emit Portorium(msg.sender, baseCost, toll);
    }

    function setAerarium(address newAerarium) external override onlyOwner {
        if (newAerarium == address(0)) revert Troll_AerariumZero();
        emit AerariumSet(aerarium, newAerarium);
        aerarium = newAerarium;
    }

    function setRate(uint256 rate) external override onlyOwner {
        if (rate > maxCustomRate) revert Troll_RateExceedsMaximum();
        emit RateSet(customRate, rate);
        customRate = rate;
    }

    function setMaxCustomRate(uint256 newMax) external onlyOwner {
        if (newMax > ABSOLUTE_MAX_RATE) revert Troll_RateExceedsMaximum();
        maxCustomRate = newMax;
        if (customRate > newMax) { emit RateSet(customRate, newMax); customRate = newMax; }
    }

    /// @notice v1.1.0: set the anti-manipulation toll floor.
    function setFlatMinimum(uint256 newMinimum) external onlyOwner {
        emit FlatMinimumSet(flatMinimum, newMinimum);
        flatMinimum = newMinimum;
    }

    function _countTrailingZeros(uint256 x) internal pure returns (uint256 count) {
        unchecked { while (x % 10 == 0 && count < 77) { x /= 10; count++; } }
    }
}
