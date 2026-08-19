// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {SpinBridge} from "../../src/SpinBridge.sol";
import {SpinBridgeMessage} from "../../src/SpinBridgeMessage.sol";

/// @dev Test harness: a deterministic attester key set + EIP-712 signing helpers that mirror what
///      the off-chain attester does (relayer/relay-logic.mjs). Signatures are returned sorted by
///      signer address ascending, exactly as `SpinBridge.deliver` requires.
contract Attesters {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256[] internal keys;
    address[] internal addrs;

    constructor(uint256 n) {
        for (uint256 i = 1; i <= n; i++) {
            keys.push(i);
            addrs.push(vm.addr(i));
        }
    }

    function all() external view returns (address[] memory) {
        return addrs;
    }

    function keyOf(uint256 i) external view returns (uint256) {
        return keys[i];
    }

    function addrOf(uint256 i) external view returns (address) {
        return addrs[i];
    }

    /// @dev Sign `m` for `bridge` (call with the DESTINATION chainId active) with the given key
    ///      indices; result sorted ascending by signer address.
    function sign(SpinBridge bridge, SpinBridgeMessage.Message memory m, uint64 epoch, uint256[] memory idx)
        external
        view
        returns (bytes[] memory sigs)
    {
        bytes32 digest = bridge.hashMessage(m, epoch);
        return signDigest(digest, idx);
    }

    /// @dev Sign a raw digest with the given key indices; sorted ascending by signer address.
    function signDigest(bytes32 digest, uint256[] memory idx) public view returns (bytes[] memory sigs) {
        uint256 n = idx.length;
        // sort idx by address (insertion sort; n ≤ 32)
        uint256[] memory sorted = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            sorted[i] = idx[i];
        }
        for (uint256 i = 1; i < n; i++) {
            uint256 j = i;
            while (j > 0 && addrs[sorted[j - 1]] > addrs[sorted[j]]) {
                (sorted[j - 1], sorted[j]) = (sorted[j], sorted[j - 1]);
                j--;
            }
        }
        sigs = new bytes[](n);
        for (uint256 i = 0; i < n; i++) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[sorted[i]], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }

    function idx1(uint256 a) external pure returns (uint256[] memory r) {
        r = new uint256[](1);
        r[0] = a;
    }

    function idx2(uint256 a, uint256 b) external pure returns (uint256[] memory r) {
        r = new uint256[](2);
        r[0] = a;
        r[1] = b;
    }

    function idx3(uint256 a, uint256 b, uint256 c) external pure returns (uint256[] memory r) {
        r = new uint256[](3);
        r[0] = a;
        r[1] = b;
        r[2] = c;
    }

    function idxRange(uint256 from, uint256 to) external pure returns (uint256[] memory r) {
        r = new uint256[](to - from);
        for (uint256 i = from; i < to; i++) {
            r[i - from] = i;
        }
    }
}
