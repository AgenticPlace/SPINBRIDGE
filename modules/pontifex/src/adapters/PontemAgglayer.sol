// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {IPons} from "../interfaces/IPons.sol";
import {IPontem} from "../interfaces/IPontem.sol";

interface IPolygonZkEVMBridgeV2 {
    function bridgeMessage(uint32 destinationNetwork, address destinationAddress, bool forceUpdateGlobalExitRoot, bytes calldata metadata) external payable;
    function networkID() external view returns (uint32);
}
interface IBridgeMessageReceiver {
    function onMessageReceived(address originAddress, uint32 originNetwork, bytes memory data) external payable;
}

/// @title PontemAgglayer — AggLayer Unified Bridge adapter (SigillumTier 0)
/// @notice v1.1.0
contract PontemAgglayer is IPontem, IBridgeMessageReceiver {
    string public constant VERSION = "1.1.0";

    error PontemAgglayer_NotBridge();
    error PontemAgglayer_UntrustedOrigin();
    error PontemAgglayer_WrongOriginNetwork();
    error PontemAgglayer_NoZeroAmount();

    IPolygonZkEVMBridgeV2 public immutable bridge;
    IPons public immutable pons;
    address public immutable issuer;
    mapping(uint32 => address) public counterpart;

    event Transitus(address indexed sender, uint32 destinationNetwork, address destinationAddress, uint256 amount);
    event Adventus(uint32 originNetwork, address destinationAddress, uint256 amount);
    event CounterpartSet(uint32 indexed networkId, address counterpart);

    constructor(address bridge_, address pons_, address issuer_) {
        bridge = IPolygonZkEVMBridgeV2(bridge_);
        pons = IPons(pons_);
        issuer = issuer_;
    }

    modifier onlyIssuer() { require(msg.sender == issuer, "Pontem: not issuer"); _; }

    function setCounterpart(uint32 networkId, address counterpart_) external onlyIssuer {
        counterpart[networkId] = counterpart_;
        emit CounterpartSet(networkId, counterpart_);
    }

    function transire(uint32 destinationNetwork, address destinationAddress, uint256 amount) external payable override {
        if (amount == 0) revert PontemAgglayer_NoZeroAmount();
        pons.burn(msg.sender, amount);
        bridge.bridgeMessage{value: msg.value}(destinationNetwork, counterpart[destinationNetwork], true, abi.encode(destinationAddress, amount));
        emit Transitus(msg.sender, destinationNetwork, destinationAddress, amount);
    }

    function onMessageReceived(address originAddress, uint32 originNetwork, bytes memory data) external payable override {
        if (msg.sender != address(bridge)) revert PontemAgglayer_NotBridge();
        if (counterpart[originNetwork] == address(0)) revert PontemAgglayer_WrongOriginNetwork();
        if (originAddress != counterpart[originNetwork]) revert PontemAgglayer_UntrustedOrigin();
        (address destinationAddress, uint256 amount) = abi.decode(data, (address, uint256));
        pons.mint(destinationAddress, amount);
        emit Adventus(originNetwork, destinationAddress, amount);
    }
}
