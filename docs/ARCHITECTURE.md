# SPINBRIDGE — architecture

SPINBRIDGE is a clean-room, MIT-licensed **EVM↔EVM burn-and-mint bridge** with two layers that are
deliberately separable:

| layer | contract | who decides |
|---|---|---|
| **Token** — xERC20 / ERC-7281 | `SpinXERC20` (+ `SpinXERC20Factory`, `SpinXERC20Lockbox`) | the token **issuer**: which bridges may mint/burn, and how much per day |
| **Settlement** — validator set | `SpinBridge` (one per chain, same address everywhere) | the bridge **owner**: attester set, threshold, peers, routes, guardian |

The token never trusts "the bridge"; it grants *this* bridge a per-day mint limit and a per-day burn
limit that refill linearly over 24 h. That is the whole security argument in one line: **a total
compromise of the bridge can move at most one day's limit per chain before the guardian pauses.**

## The one flow

```
      chain A (source)                          attesters                        chain B (destination)
┌────────────────────────┐            ┌────────────────────────────┐        ┌────────────────────────────┐
│ user ─send()─▶ SpinBridge│           │ watch Sent on A            │        │ anyone ─deliver(m, sigs)─▶ │
│   (no fee: whole amt)  │  Sent(opId,│ check B: peer/route/epoch  │ sigs   │   SpinBridge               │
│   └ xSCI.burn(user,amt) │──Message)─▶│ sign EIP-712 under B's     │───────▶│   ├ dst chain/bridge == me │
│     (A-bridge BURN limit)│           │   domain, epoch = B.epoch  │        │   ├ peers[srcChain]==srcBr │
└────────────────────────┘            └────────────────────────────┘        │   ├ routes[dstTok][src]==  │
                                                                             │   ├ !delivered[opId]       │
   canonical asset?  sendCanonical():                                        │   ├ ≥threshold, ascending, │
   canonical → SpinXERC20Lockbox (unlimited, 1:1) → xSCI → same burn path    │   │  isAttester, epoch     │
                                                                             │   └ xSCI.mint(recipient)   │
                                                                             │     (B-bridge MINT limit)  │
                                                                             └────────────────────────────┘
```

* **`send(token, amount, dstChainId, recipient)`** — checks `peers[dst]` and `routes[token][dst]`, burns the
  whole `amount` from the caller through the token's per-bridge burn limit, and emits
  `Sent(opId, dstChainId, recipient, Message)`. There is no bridge fee. BANKON's one fee is PHI, paid in native
  coin and charged by SPINTRADE's route before it calls the bridge.
* **`sendWithPayload(…, bytes32 payloadHash)`** and **`sendCanonicalWithPayload`** — the same, plus a hash that
  the attesters sign as part of the message. SPINTRADE uses it for swap-on-arrival: the recipient is
  `SpinArrival`, and `payloadHash = keccak256(order)`. The bridge never reads the hash, calls the recipient or
  learns about pools. The arrival contract checks the hash. A plain `send` carries `0x0`.
* **`sendCanonical(xToken, amount, dst, recipient)`** — for a canonical asset (SCIEN·TIFIC on its home
  chain): pulls the canonical token (credits the *received* delta), wraps it 1:1 through the
  owner-registered lockbox into the xERC20 (credits the *minted* delta), then burns exactly as `send`.
  Nothing is stranded and no allowance survives the call.
* **`deliver(Message, bytes[] sigs)`** — permissionless. Verifies, in order: destination chain and
  bridge are *this*; the message's `srcBridge` is the trusted `peers[srcChainId]`; the route
  `routes[dstToken][srcChainId] == srcToken` is registered *here too*; amount/recipient sane; opId not
  delivered; `threshold ≤ sigs ≤ attesterCount`; each signature recovers (OZ ECDSA: low-s, valid v,
  non-zero) to an attester, in **strictly ascending** address order (dedup + bounded loop); then marks
  delivered and mints through *this* bridge's mint limit.

## Message, digest, opId, epoch

```solidity
struct Message { uint256 srcChainId; address srcBridge; uint256 dstChainId; address dstBridge;
                 address srcToken;   address dstToken;  address sender;     address recipient;
                 uint256 amount;     uint256 nonce; }
```

* **Typed data** = `Message` + `uint64 epoch`, EIP-712 domain `{name:"SpinBridge", version:"1",
  chainId: <destination>, verifyingContract: <destination bridge>}`. A signature is therefore valid on
  exactly one bridge, on exactly one chain, under exactly one attester epoch.
* **opId** = `keccak256(abi.encode(srcChainId, srcBridge, nonce))` — the replay-guard key. It does
  **not** include the epoch, so an attester rotation voids outstanding signatures without orphaning
  the message: the new set simply re-signs and the same opId delivers (proven in `test_epochBump…`
  and the e2e).
* `Message` has 11 fields: `…, amount, nonce, bytes32 payloadHash`. `MESSAGE_TYPEHASH = 0x1d5ba03d…f2f1`.
  Pinned digest vectors: plain `0x6e54fe52…427df`, payload `0xab…ab` `0x281354ed…e14b`. The forge tests, the
  relayer selftest and `sdk/vectors.json` share them.

## Roles

| role | powers | intended holder |
|---|---|---|
| **owner** (`Ownable2Step`) | `setAttesters` (bumps epoch), `setPeer`, `setRoute`, `setLockbox`, `setGuardian`, `unpause`, `pause` | OVERLORD → handed to a multisig / OVERSEER (2-step) |
| **guardian** | `pause` only | a fast single key / bot; can stop, can never restart |
| **attesters** (M-of-N ≤ 32) | sign messages off-chain | independent operators, hardware keys |
| **relayer** | submits `deliver` | anyone — permissionless; gas-payer only |
| **token owner** (`SpinXERC20`) | `setLimits(bridge, mint, burn)` per bridge | the issuer (may be the same multisig) |

## Same address on every chain

`SpinXERC20Factory`, `SpinXERC20` and `SpinBridge` are deployed by CREATE2 through the keyless
deployer `0x4e59b44847b379578588920cA78FbF26c0B4956C` (forge's default, pre-deployed on anvil, present
on all 9 rail chains — see `deploy/spinbridge-legs.json`). The address is a pure function of
`(SALT_TAG, initcode)`, and initcode = one **london** artifact + `(owner, attesters,
threshold)`. Keep those identical on every chain and the peer bridge/peer token *are* your own
addresses (the deploy script wires `setPeer(cid, self)` / `setRoute(token, cid, token)`).

The token salt is additionally bound to the **deployer** and the **symbol** inside the factory so nobody
can pre-claim our token address on a chain we have not reached yet.

A second token path goes through the Create3d factory (`SpinXERC20Create3dFactory`, `script/DeployToken.s.sol`):
there the address depends on the deployer, the salt tag, the symbol and the decimals, and not on the build, the
name or the owner. It needs PUSH0 (a `shanghai` build), so it sits beside the `london` path and does not replace
it. See [`TOKEN_DEPLOY.md`](TOKEN_DEPLOY.md).

## Non-goals (v1)

* No generic message passing / arbitrary calls — one message type, one action (mint). `payloadHash` is data the
  recipient checks. It is not a call.
* No auto-unwrap on delivery (recipients call `lockbox.withdraw` on the canonical chain).
* No optimistic/intent fast-fill lane and no external verifier network (LayerZero/CCIP/Hyperlane); the
  attester set *is* the verifier. Either can be layered later behind the same `Message`.
* No bridge fee of any kind. PHI (native coin, 100% to bankon.eth) is charged by SPINTRADE, not here.
