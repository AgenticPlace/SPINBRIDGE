// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice FORK REHEARSAL ONLY. Stands in for iNFT_7857 on a chain where it is not deployed yet.
///         The hook only calls balanceOf on it (AgentHolderFeeHook.sol, _holds). Never deploy this to a real chain
///         as "the iNFT": test/run/hook-fork.sh deploys it on an anvil fork and nowhere else.
contract RehearsalNFT {
    mapping(uint256 => address) public ownerOf;
    mapping(address => uint256) public balanceOf;
    uint256 public nextId = 1;

    function mint(address to) external returns (uint256 id) {
        id = nextId++;
        ownerOf[id] = to;
        balanceOf[to]++;
    }
}
