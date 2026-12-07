// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title  AgentPass: a testnet stand-in for iNFT_7857, for showing AgentHolderFeeHook on a live v4 pool
/// @notice The hook gives a lower fee to an address that holds an agent token. iNFT_7857 is deployed on Hedera
///         testnet, not on the Uniswap v4 testnets, so on those this pass plays its part: the hook only calls
///         balanceOf on it. Anyone may mint one pass, free, to see their own fee change. It has no other use and
///         is not the iNFT. Passes cannot be moved.
contract AgentPass {
    string public constant name = "AgenticPlace agent pass (testnet stand-in for iNFT_7857)";
    string public constant symbol = "aPASS";

    error AlreadyHolds();

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);

    mapping(uint256 => address) public ownerOf;
    mapping(address => uint256) public balanceOf;
    uint256 public totalSupply;

    /// @notice Mint one pass to the caller. One per address.
    function mint() external returns (uint256 id) {
        if (balanceOf[msg.sender] != 0) revert AlreadyHolds();
        id = ++totalSupply;
        ownerOf[id] = msg.sender;
        balanceOf[msg.sender] = 1;
        emit Transfer(address(0), msg.sender, id);
    }
}
