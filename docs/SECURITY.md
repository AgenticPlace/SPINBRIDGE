# SPINBRIDGE — security model and review

**Trust model.** SPINBRIDGE is a *validator-set* bridge: `deliver` mints iff ≥ `threshold` of an
owner-set attester list signed the message under the destination's EIP-712 domain and current epoch.
There is no on-chain proof of the source chain; the honesty assumption is "fewer than `threshold`
attester keys are compromised at once". Everything else in the design exists to (a) make forging a
valid quorum impossible without those keys and (b) **bound the damage** if the assumption fails.

The bound is the token layer: `SpinXERC20` grants *this bridge* a mint limit and a burn limit per chain
that refill linearly over 24 h. Owner-set, issuer-controlled, and independent of the attester set.

## Exploit-class map (from `~/DeltaVerse/docs/SPINTRADE_BRIDGE_EXPLOIT_REVIEW.md`, extended)

| class (incident) | how it happened | SPINBRIDGE |
|---|---|---|
| **Signer-key compromise** (Ronin, Harmony, Orbit, Multichain) | validators/MPC keys stolen → unlimited mint/unlock | M-of-N with `threshold` you choose (recommend ≥ 3-of-5 independent operators); `setAttesters` **rotation bumps `attesterEpoch`** and voids every outstanding signature; `guardian` fast-pause; **per-bridge daily mint limit caps the loss per chain**; owner is `Ownable2Step` → multisig/OVERSEER |
| **Arbitrary call / role hijack** (Poly Network) | cross-chain call to the privileged contract changed the keeper | no user-supplied targets or calldata anywhere; `deliver` does exactly one thing (`IXERC20.mint`); governance functions are owner-only and not reachable through a message |
| **Verification bug / zero-default trust** (Nomad, BNB, Wormhole) | acceptable-root defaulted to trusted; proof check bypassed | attesters and threshold are set in the constructor (`threshold ≥ 1`); `delivered` defaults false → nothing is deliverable without a quorum; digest bound to `chainId` + `verifyingContract` + `epoch`; **strictly ascending unique signers** (no duplicate-signature threshold bypass); OZ `ECDSA.tryRecover` (rejects high-s / bad v) + explicit zero-address rejection; explicit `dstChainId`/`dstBridge`/`peer`/`route` checks so a message for another chain, another bridge, or an unrouted token is refused even if signed |
| **Mint without lock** (Qubit) | fake deposit path minted the wrapped asset | canonical path credits *received* deltas twice (canonical→bridge, lockbox mint→bridge); `SpinXERC20Factory.deployLockbox` is **token-owner-only** and the token accepts a lockbox **once** (fixes two issues found in the ported source); the lockbox is unlimited only because it is 1:1 collateralised by construction |
| **Approval / call-forwarding drains** (LI.FI, Socket) | router with arbitrary call + users' standing approvals | no forwarding; the bridge holds no standing approvals — `sendCanonical` uses an exact `forceApprove` consumed in the same call (asserted in tests: allowance 0 after) |
| **Blind signing / UI substitution** (Radiant, Bybit) | signers approved what they could not read | attesters sign a **typed, human-readable EIP-712 struct** with every field the destination enforces; the relayer preflights `deliver` with `eth_call` and refuses to submit anything the contract would reject |
| **Upgrade / proxy admin** (Multichain, many) | admin key or proxy upgrade path | not upgradeable, no proxy, no `delegatecall`, no fee path at all |
| **Reentrancy** | callbacks during mint/burn | `nonReentrant` on all three value paths; effects (`delivered[opId] = true`, nonce++) before interactions |
| **Fee-on-transfer / non-standard tokens** (SPINTRADE audit F1) | crediting the requested amount, not the received | balance-delta accounting on both hops of `sendCanonical`; `SafeERC20`; the fee-on-transfer test proves the mint on B equals what is actually locked |
| **Pause / kill switch abuse** (SPINTRADE F3, censorship concern) | | guardian can pause both value paths but **cannot unpause**; owner unpauses; a pause never moves funds |
| **Per-tx / daily caps** (SPINTRADE F4) | | the xERC20 per-bridge limits are the daily cap; issuer-controlled, per chain |
| **Stuck funds** (SPINTRADE F5 timeout-refund) | | there is **no escrow** to refund: value is burned at source and minted at destination. If the attester set is unavailable, funds are not lost — the owner rotates attesters (`epoch++`) and the new set re-attests the same opId (proven in tests + e2e). Residual: **liveness depends on governance being able to rotate**. |

## Findings fixed while building (this repo)

1. `SpinXERC20Factory` salt was caller-independent → anyone could pre-deploy "our" token address on an
   undeployed chain as owner. **Fixed:** salt = `keccak256(deployer, salt, symbol)`.
2. `deployLockbox` was permissionless and `setLockbox` re-settable → unlimited mint via a lockbox over a
   worthless base token. **Fixed:** owner-only + set-once (`IXERC20_LockboxAlreadySet`).
3. `sendCanonical` originally burned the amount *received from the user* rather than the amount *minted
   by the lockbox* — a fee-on-transfer canonical would strand value. **Fixed** (caught by
   `test_sendCanonical_feeOnTransferCanonical_creditsDelta`): burn the xERC20 delta.

## The owner cannot be made to compromise the bridge for ever

Every owner power that could mint or misroute value can be given up, one way, with `SpinBridge.renounce(powers)`.
`renounced()` shows what is gone; bits are only added, and they survive a change of owner.

| Power | Bit | What giving it up ends | What stays |
|---|---|---|---|
| `POWER_ATTESTERS` | 1 | `setAttesters`: the set and threshold are fixed for good | — |
| `POWER_PEERS` | 2 | trusting a new bridge, or repointing a leg | `setPeer(chain, 0)` closes a leg |
| `POWER_ROUTES` | 4 | mapping a token to a new remote token | `setRoute(token, chain, 0)` closes a route |
| `POWER_LOCKBOXES` | 8 | registering a lockbox | `setLockbox(token, 0)` removes one |
| `POWER_GUARDIAN` | 16 | appointing, replacing or removing the guardian | the guardian in office keeps `pause` |

`pause` (owner or guardian) and `unpause` (owner) are not powers: they stop and restart the bridge and cannot move
value. `renounceOwnership()` gives up all five and the restart with them.

The token issuer has the matching step: `SpinXERC20.renounceLimitRaises()` ends, for good, raising any bridge's
limit and admitting a new bridge. Lowering always works, so a bridge can still be cut off.

Read before giving up `POWER_ATTESTERS`: a compromised attester can then never be rotated out. The answers left are
the pause and the issuer lowering this bridge's limits. Give it up only when the set is one you would keep for good.

Tests: `contracts/test/SpinBridge.powers.t.sol` (9, one fuzz property).

## The heaviest delivery

32 attesters, all 32 signatures, a recipient that has never held the token, the bridge's first use of its limit:
**268,014 execution gas** (`test_gas_heaviestDelivery_32of32`; the test fails above 400,000). The transaction also
pays for about 5 kB of calldata. The relayer never sends a fixed figure: it estimates each delivery and adds 25 %.
A chain may charge more for the same call (Hedera's first credit to a new account does): measure there first.

## Residual risks and operating requirements

* **Attester opsec is the perimeter.** Independent operators, hardware keys, no shared hosting;
  `threshold` ≥ ⌈N/2⌉+1; verify the typed data you sign. A stolen quorum is bounded by the daily
  limits — set them to what you can afford to lose per chain per day, not to "unlimited".
* **Owner key** must be a multisig with a timelock before any mainnet deployment (reuse the
  `BridgeOracleMultisigTimelock` pattern from DeltaVerse or a Safe). Owner powers are large (attesters,
  routes) but slow-moving; the guardian is the only fast key and it can only stop.
* **Route/peer misconfiguration** cannot mint (both sides must agree) but can strand: a `send` to a
  chain whose destination has no matching route burns and can never be delivered until the route is set.
  The deploy script wires both sides symmetrically; check `deploy/spinbridge-legs.json` before opening a leg.
* **Liveness** = attester availability + governance's ability to rotate. Monitor pooled-but-undelivered
  opIds (the relayer state file lists them with reasons).
* **xERC20 lockbox is unlimited by design.** Only register a lockbox over the *genuine* canonical asset;
  the factory now enforces token-owner-only, once.
* **Not audited.** The release gate (`scripts/release-gate.sh`, green 16/16) is evidence, not an audit. It covers:
  - 52 forge tests, including 3 × 512-run fuzz properties, and 14 for the Create3d token path;
  - Slither, with 0 High and 2 Medium, both triaged as false positives in `contracts/slither-triage.json`;
  - 61 relayer self-tests and 7 anvil send tests;
  - the 34-assertion two-chain e2e for both asset families, and the 32-assertion token e2e;
  - a check that no private key is written in the repository;
  - a three-chain testnet rehearsal on forks.

  Commission a professional review before any value goes live.
* **Keys.** No private key is written in this repository (`scripts/no-keys.mjs`, in the gate and CI). Local runs
  let anvil sign for its own dev accounts. The relayer takes keys from the environment, or takes addresses only
  (`SPINBRIDGE_ATTESTER_ACCOUNTS`, `SPINBRIDGE_RELAYER_ACCOUNT`) and asks the node at the destination's rpc to
  sign; it recovers each returned signature and pools it only if it is the named account's. In that mode the rpc
  is trusted with the key, so it must be a node or signer you run. Earlier commits in the history still contain
  anvil's public dev keys; they guard nothing.
* **The Create3d token path** trusts the Create3d factory at the address given: the token factory refuses one
  whose runtime code hash is not the canonical one. An address there depends on the deployer and the salt, not on
  the code, so `deploy/token-deploy.mjs` compares the deployed code across chains ([TOKEN_DEPLOY.md](TOKEN_DEPLOY.md)).
* **`modules/pontifex`** is a separate, older token layer and is outside everything above: upgrade-shaped proxies,
  its own factory, 8 untriaged Slither results, no audit. Its v1.1.0 let anyone attach a lockbox to anyone's token;
  v1.1.1 here fixes that. Nothing in `contracts/` imports it.
* **Gas spikes** cannot strand the relayer. Deliveries start at the node's fees and are replaced with the same nonce
  at +15 % every ~6 blocks, never past a chain's `maxGasGwei`. A delivery left pending resumes on the same nonce on
  the next pass, so a second competing delivery is never sent (`relayer/send.mjs`).

## What was checked in this pass

Access control (owner/guardian/attester separation), signature verification (domain, epoch, ordering,
malleability, zero address, count bounds), replay, CEI + reentrancy guards, integer safety (0.8.24;
no fee: the minted amount equals the burned amount, asserted in fuzz), limit accounting (fuzz),
`payloadHash` bound into the digest (a stripped or altered hash is refused, in the forge tests and the e2e), no arbitrary external calls, no standing approvals, deterministic-address salt
binding, lockbox set-once, pause semantics, Ownable2Step handoff.
