# A Stacks leg for SPINBRIDGE (design; nothing built)

SPINBRIDGE is the cross-chain swap **containment** layer. It burns on the source chain, collects M-of-N
attester signatures, and lets a permissionless `deliver` mint on the destination inside per-bridge daily
limits. Every leg today is EVM. This page records what a Stacks leg would take, and where Zest Stacks Swap
fits. **The short answer: SPINBRIDGE delivers, and SPINTRADE swaps.** Settlement through Zest stays on
SPINTRADE's side of the boundary, as [`INTEGRATION.md`](INTEGRATION.md) already requires.

Status 2026-09-23: design only. No contract, relayer or config in this repository changes.

## Why there is no slot for Stacks today

| Where | What assumes EVM |
|---|---|
| `contracts/src/SpinBridgeMessage.sol` `Message` | `uint256 srcChainId/dstChainId`, and `address` for bridges, tokens, sender and recipient. A Stacks principal is a version byte + hash160 + an optional contract name, which is not 20 bytes |
| EIP-712 domain | `chainId` + `verifyingContract` (an EVM address) |
| `deploy/spinbridge-legs.json` | legs are EVM chain ids; the deploy is CREATE2 at the same address everywhere |
| `relayer/relay-logic.mjs` | reads `Sent` logs and submits `deliver` over JSON-RPC |

## What a Stacks leg needs

### 1. A message that can name a Stacks principal

The `Message` shape is `v1` and stays as it is for EVM↔EVM. A `v2` typehash adds `bytes32 dstChainKey` and
`bytes recipient`:
- `dstChainKey` is `keccak256("stacks:1")`, the CAIP-2 id. Numeric chain ids are not used for Stacks, so
  nothing can collide with an EVM chain id.
- `recipient` is the SIP-005 serialisation of the principal (`0x05 ‖ version ‖ hash160`, or `0x06 ‖ … ‖ name`).
  That is exactly what the Clarity side can `from-consensus-buff?` back into a `principal`.

### 2. A Clarity `deliver` that checks the same attester signatures

Clarity can verify the EVM attesters' signatures directly, so there is no second attester set:
- `keccak256` is a Clarity builtin, so the contract rebuilds the v2 EIP-712 digest itself.
- `secp256k1-recover?` returns the **compressed** public key.
- **Clarity 6's `secp256k1-decompress?`** gives the 64-byte key, and `keccak256` of that, sliced to its last
  20 bytes, is the attester's Ethereum address.
- **The Stacks leg therefore needs Clarity 6 (epoch 4.0).** On Clarity 5 or earlier, the attester set would
  have to be re-keyed as Stacks principals.

The rest mirrors `SpinBridge.deliver`:
- the attester set and threshold, fixed per epoch;
- replay protection by `opId` in a map;
- a per-bridge daily mint limit;
- a guardian that can only pause.

The Stacks token is a SIP-010 `xSCI` / `xwAR` whose `mint`/`burn` are gated on `contract-caller` = the Stacks
bridge contract, in the xERC20 limits pattern.

### 3. Config and relayer

Add a non-EVM leg to `deploy/spinbridge-legs.json` beside the numeric ones, so `chains_from_legs` can skip it
without breaking:

```json
"nonEvmLegs": {
  "stacks:1": { "vm": "clarity", "clarity_version": 6, "epoch": "4.0",
                "bridge": null, "token": null, "api": "https://api.hiro.so", "status": "designed" }
}
```

The relayer gets a Stacks adapter beside the EVM one in `relayer/relay-logic.mjs`. It watches `print` events
from the Stacks bridge (Hiro `/extended/v1/contract/<id>/events`) and submits `deliver` as a signed contract
call. The pattern to copy is SPINTRADE's `legs/algorand-peg/relayer/`, which is already chain-agnostic
(lock → attest → deliver with a deadline).

## Where Zest Stacks Swap fits, and where it does not

**SPINBRIDGE should not call Zest.** The boundary table in [`INTEGRATION.md`](INTEGRATION.md) forbids the bridge from calling
user-supplied targets or holding approvals. A "deliver-and-swap" would do both: it would need a swap route
supplied by the user, and the bridge would briefly own the minted tokens in order to spend them.

The contained flow is two transactions, with the boundary between them:

```
EVM:     SpinBridge.send(xSCI, amount, "stacks:1", recipient)          ── burn, attest
Stacks:  spinbridge-stacks.deliver(msg, sigs)                          ── mint xSCI to recipient   [SPINBRIDGE]
Stacks:  recipient signs spintrade-zest-route.route-xyk(...)           ── swap via Zest            [SPINTRADE]
         (min-out > 0, skim u0, adapter pinned, deadline = block height)
```

SPINTRADE quotes the whole route as a bridged-route venue: `core/middleware/arliq/bridged_route.py` for the
transfer plus `core/middleware/stacks_swap.py` for the Stacks hop. It hands the signer two unsigned calls, and it
never signs either one. The door contract `spintrade-zest-route` is pinned and ownerless, and its behaviour is
proved against the real Zest router on a mainnet fork (`SPINTRADE/legs/stacks/fork/tests`).

If a one-transaction UX is ever required, the composition belongs in a **SPINTRADE** contract that the
recipient calls. It would claim the delivered xSCI and route it in the same call. The bridge's "deliver
mints to the recipient, full stop" invariant stays intact.

## References

- Zest Stacks Swap principals, sources and governance: `~/bankonvault/zest/` (`STACKS_SWAP.md`, `CONTRACTS.md`,
  `GOVERNANCE_RISK.md`).
- Clarity version and epoch matrix, and `as-contract?` allowances: the `clarity` skill.
