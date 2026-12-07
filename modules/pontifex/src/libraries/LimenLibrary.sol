// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {IPons} from "../interfaces/IPons.sol";
/// @title LimenLibrary — time-based rate-limit math (24h linear replenishment)
/// @dev Math identical to audited defi-wonderland/xERC20 reference
library LimenLibrary {
    uint256 internal constant DURATION = 1 days;

    function getCurrentLimit(IPons.Limen memory l) internal view returns (uint256 limit) {
        limit = l.currentLimit;
        if (limit == l.maxLimit) return limit;
        if (l.timestamp + DURATION <= block.timestamp) return l.maxLimit;
        uint256 timePassed = block.timestamp - l.timestamp;
        uint256 calculated = limit + (timePassed * l.ratePerSecond);
        return calculated > l.maxLimit ? l.maxLimit : calculated;
    }

    function useLimen(IPons.Limen storage l, uint256 amount) internal {
        uint256 current = getCurrentLimit(l);
        l.timestamp = block.timestamp;
        l.currentLimit = current - amount;
    }

    function changeLimen(IPons.Limen storage l, uint256 newMaxLimit) internal {
        uint256 oldMax = l.maxLimit;
        uint256 currentNow = getCurrentLimit(l);
        uint256 newCurrent;
        if (oldMax > newMaxLimit) {
            uint256 diff = oldMax - newMaxLimit;
            newCurrent = currentNow > diff ? currentNow - diff : 0;
        } else {
            newCurrent = currentNow + (newMaxLimit - oldMax);
        }
        l.maxLimit = newMaxLimit;
        l.currentLimit = newCurrent;
        l.ratePerSecond = newMaxLimit / DURATION;
        l.timestamp = block.timestamp;
    }
}
