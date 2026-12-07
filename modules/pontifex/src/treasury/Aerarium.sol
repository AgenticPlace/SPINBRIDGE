// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Aerarium — the treasury that receives tolls
/// @notice v1.1.0 — closes the toll -> maintenance loop. Splits incoming tolls:
///         custodiaShare (bridge maintenance/monitoring) and praemiaShare
///         (validator reward top-ups, forwarded to the openBDK ValidatorRegistry
///         or DAIO treasury). Shares are basis points summing to 10_000.
contract Aerarium is Ownable2Step, ReentrancyGuard {
    string public constant VERSION = "1.1.0";

    error Aerarium_SharesInvalid();
    error Aerarium_TransferFailed();
    error Aerarium_ZeroAddress();

    event Receptum(address indexed from, uint256 amount);
    event Distributum(uint256 toCustodia, uint256 toPraemia);
    event DestinationsSet(address custodiaFund, address praemiaFund);
    event SharesSet(uint16 custodiaBps, uint16 praemiaBps);

    address public custodiaFund;   // bridge maintenance & monitoring
    address public praemiaFund;    // validator rewards (ValidatorRegistry / DAIO)
    uint16  public custodiaBps;    // default 7000 (70%)
    uint16  public praemiaBps;     // default 3000 (30%)

    constructor(address initialOwner, address custodiaFund_, address praemiaFund_) Ownable(initialOwner) {
        if (custodiaFund_ == address(0) || praemiaFund_ == address(0)) revert Aerarium_ZeroAddress();
        custodiaFund = custodiaFund_;
        praemiaFund = praemiaFund_;
        custodiaBps = 7000;
        praemiaBps = 3000;
    }

    receive() external payable { emit Receptum(msg.sender, msg.value); }

    /// @notice Distribute accumulated tolls per configured shares. Permissionless.
    function distribuere() external nonReentrant {
        uint256 balance = address(this).balance;
        if (balance == 0) return;
        uint256 toCustodia = (balance * custodiaBps) / 10_000;
        uint256 toPraemia = balance - toCustodia;
        if (toCustodia > 0) {
            (bool ok1, ) = payable(custodiaFund).call{value: toCustodia}("");
            if (!ok1) revert Aerarium_TransferFailed();
        }
        if (toPraemia > 0) {
            (bool ok2, ) = payable(praemiaFund).call{value: toPraemia}("");
            if (!ok2) revert Aerarium_TransferFailed();
        }
        emit Distributum(toCustodia, toPraemia);
    }

    function setDestinations(address custodiaFund_, address praemiaFund_) external onlyOwner {
        if (custodiaFund_ == address(0) || praemiaFund_ == address(0)) revert Aerarium_ZeroAddress();
        custodiaFund = custodiaFund_;
        praemiaFund = praemiaFund_;
        emit DestinationsSet(custodiaFund_, praemiaFund_);
    }

    function setShares(uint16 custodiaBps_, uint16 praemiaBps_) external onlyOwner {
        if (uint256(custodiaBps_) + uint256(praemiaBps_) != 10_000) revert Aerarium_SharesInvalid();
        custodiaBps = custodiaBps_;
        praemiaBps = praemiaBps_;
        emit SharesSet(custodiaBps_, praemiaBps_);
    }
}
