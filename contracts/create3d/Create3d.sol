// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title Create3d — DeltaVerse deterministic deploy (a CREATE3 variant).
 * @notice ONE address on EVERY chain for a given (deployer, salt) — **independent of the deployed
 *         contract's bytecode AND its constructor arguments.** This is the property CREATE2 lacks:
 *         a CREATE2 address is `f(factory, salt, initCode)`, so changing the ctor args (e.g. the
 *         SCIENTIFIC `overlord`) or the bytecode changes the address. create3d fixes the address to
 *         `f(this factory, deployer, salt)` only.
 *
 * HOW (the CREATE3 technique):
 *   1. CREATE2-deploy a tiny FIXED proxy (constant initcode → constant CREATE2 address for a salt).
 *   2. The proxy CREATEs the real contract from the creationCode you pass. A plain CREATE address is
 *      `f(proxy, nonce=1)`, and the proxy address is `f(factory, salt)` — so the final address depends
 *      on neither your bytecode nor your ctor args. Same salt ⇒ same address, any code, any chain.
 *
 * SAME ADDRESS ACROSS CHAINS: deploy THIS factory itself via CREATE2 (Nick's factory `0x4e59…956C`)
 * with a fixed salt + empty ctor, so `Create3d` sits at one address on every chain; then every
 * create3d deployment inherits one address everywhere. Salts are namespaced by `msg.sender`, so
 * different deployers can never collide or grief each other's addresses.
 *
 * Clean-room; the 16-byte proxy is the canonical CREATE3 child bytecode (Solmate / 0xSequence).
 */
contract Create3d {
    // proxy initcode: returns runtime `36 3d 3d 37 36 3d 34 f0` = CALLDATACOPY(target code) then CREATE it.
    bytes internal constant PROXY_INITCODE = hex"67363d3d37363d34f03d5260086018f3";
    bytes32 internal constant PROXY_INITCODE_HASH = keccak256(PROXY_INITCODE);

    event Deployed(address indexed deployer, bytes32 indexed salt, address deployed);

    error ProxyFailed();
    error InitFailed();
    error AlreadyDeployed(address at);

    /// Deploy `creationCode` (contract bytecode ++ abi.encode(ctorArgs)) to the deterministic address
    /// for (msg.sender, salt). Forwards `msg.value` to a payable constructor. Reverts if that address
    /// is already occupied on this chain (idempotency is the caller's to check via `addressOf`).
    function deploy(bytes32 salt, bytes calldata creationCode) external payable returns (address deployed) {
        bytes32 ns = _namespaced(msg.sender, salt);
        deployed = _addressOf(ns);
        if (deployed.code.length != 0) revert AlreadyDeployed(deployed);

        // 1) CREATE2 the fixed proxy at the namespaced salt
        bytes memory init = PROXY_INITCODE;
        address proxy;
        assembly {
            proxy := create2(0, add(init, 0x20), mload(init), ns)
        }
        if (proxy == address(0)) revert ProxyFailed();

        // 2) proxy CREATEs the target from the creationCode (with any value)
        (bool ok, ) = proxy.call{value: msg.value}(creationCode);
        if (!ok || deployed.code.length == 0) revert InitFailed();

        emit Deployed(msg.sender, salt, deployed);
    }

    /// Predict the deterministic address for (deployer, salt) — same on every chain, before deploy.
    function addressOf(address deployer, bytes32 salt) external view returns (address) {
        return _addressOf(_namespaced(deployer, salt));
    }

    /// Whether that address is already occupied on THIS chain.
    function isDeployed(address deployer, bytes32 salt) external view returns (bool) {
        return _addressOf(_namespaced(deployer, salt)).code.length != 0;
    }

    // ───────────────────────── internals ─────────────────────────

    function _namespaced(address deployer, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(deployer, salt));
    }

    function _addressOf(bytes32 ns) internal view returns (address) {
        // CREATE2 address of the proxy
        address proxy = address(uint160(uint256(keccak256(
            abi.encodePacked(bytes1(0xff), address(this), ns, PROXY_INITCODE_HASH)
        ))));
        // CREATE address of the target = keccak(rlp([proxy, nonce=1])); 0xd694 = RLP(list, 20-byte addr, 0x01)
        return address(uint160(uint256(keccak256(
            abi.encodePacked(bytes1(0xd6), bytes1(0x94), proxy, bytes1(0x01))
        ))));
    }
}
