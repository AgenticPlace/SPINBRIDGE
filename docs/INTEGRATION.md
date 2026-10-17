# SPINBRIDGE ⟂ SPINTRADE ⟂ wARbridge — the boundary

Three systems touch the AR-liquidity story. They are deliberately separate repositories, trust roots and
key sets. This page says who does what, who never does what, and how they call each other.

## One sentence each

* **SPINBRIDGE** (this repo) — an EVM↔EVM **transport** for xERC20 tokens: burn on the source chain, M-of-N
  attester signatures, permissionless `deliver` mints on the destination inside per-bridge daily limits.
* **wARbridge** (`~/PYTHAI/wARbridge`) — the AR↔wAR **custody bridge**: native AR arrives at watchmen custody
  on Arweave, a k-of-n watchmen quorum `mintWrapped`s wAR (12 dec) on Ethereum; `burnWrapped` releases AR.
* **SPINTRADE** (`~/PYTHAI/spintrade`) — the CEX/DEX **middleware**: prices, sizes and routes; its
  `middleware/arliq` sources AR on Kraken and points it at wARbridge custody; it never mints, attests, relays or
  signs a chain transaction.

## Boundary table

| system | carries | trust root | signs | never |
|---|---|---|---|---|
| **SPINBRIDGE** | xERC20 tokens between EVM chains (xSCI, xwAR, …) | M-of-N attesters (EIP-712, epoch), owner multisig, guardian pause, **per-bridge daily mint/burn limits set by the token issuer** | attesters sign messages; the relayer signs `deliver` (anyone may) | touch Kraken, native AR, or any wARbridge/SPINTRADE key; call user-supplied targets; hold approvals |
| **wARbridge** | AR ⇄ wAR (Ethereum, 12 dec) | watchmen k-of-n; immutable `LiquidityController` (`dailyCap`, `sweep()` permissionless) | watchmen sign `mintWrapped`/`unlock` proofs | touch Kraken; redirect the sweep; upgrade |
| **SPINTRADE arliq** | nothing on-chain — it plans and prices | Kraken **sourcer key: Query + Trade + Withdraw-to-WHITELISTED-only** (`warbridge_custody`), separate from the no-withdraw distributor key | Kraken API requests only (validate/preview in this release) | mint, attest, relay, sign chain txs; hold a chain key; withdraw anywhere but the whitelisted label |

## Call graph

```
SPINTRADE arliq.orchestrator ──► Kraken   Ticker/Depth/AssetPairs (public) · AddOrder(validate=true) · WithdrawInfo(preview)
                              ──► wARbridge  eth_call wAR.balanceOf(LiquidityController), remainingToday()   [read]
                              ──► UNSIGNED  {LiquidityController.sweep()} / {WARbridge.burnWrapped(...)}     [handed to a signer]
SPINTRADE arliq.bridged_route ──► spinbridge (Python SDK, this repo sdk/python) quote()/build_send()          [read + unsigned]
                                   └──► SpinBridge views on both chains (feeBps, quoteFee, peers, routes, paused, lockboxOf, limits, epoch, threshold)
SPINBRIDGE relayer            ──► SpinBridge.deliver(Message, sigs)                                            [the only writer here]
wARbridge watchmen            ──► WARbridge.mintWrapped                                                        [the only wAR minter]
```

## Sequence — AR on Kraken → wAR on Ethereum → xwAR on an L2 pool

```
Kraken (AR)  ── arliq: buy AR, withdraw → whitelisted custody label ──►  Arweave custody (watchmen)
                                                                            │ attest arrival, k-of-n sign
                                                                            ▼
Ethereum:  WARbridge.mintWrapped → wAR to LiquidityController ── sweep() (≤ dailyCap) ──► wAR/USDC pool (price feed for arliq)
              │
              │  operator/anyone: SpinBridge.sendCanonical(xwAR, amount, 8453, recipient)
              │      = SpinXERC20Lockbox locks wAR 1:1 → xwAR minted to the bridge → burned (source burn limit)
              ▼  Sent(opId, Message)
SPINBRIDGE attesters (≥ threshold) sign under Base's domain + epoch ─► relayer/anyone: SpinBridge.deliver on Base
              ▼
Base:      xwAR minted to recipient (destination mint limit) → L2 pool / SPINTRADE "bridged route" venue
Reverse:   xwAR.send on Base → deliver on Ethereum → lockbox.withdraw → wAR → (discount) burnWrapped → AR → Kraken sell
```

## Config contract

| this repo | spintrade | meaning |
|---|---|---|
| `deploy/spinbridge-legs.json → assets.xwar` (tokenName/Symbol/decimals 12, canonical wAR **null**, legs 1/8453/42161/10, status planned) | `config/chains.json → arliq.spinbridge{legs, asset:"xwar", l2_chain_ids}` | which family SPINTRADE quotes as the bridged route |
| `deploy/predictedAddresses.xwar` (after `node deploy/deploy-multichain.mjs --asset xwar`) or `contracts/deployments/<chainId>.json` | `spinbridge.chains_from_legs(...)` / `chains_from_deployments(...)` | how the SDK finds bridge/token addresses |
| SpinXERC20 `decimals = 12` for xwAR (the lockbox mints base units 1:1 with the canonical) | `arliq.war.decimals = 12` | one number, two places — keep equal |
| — | `arliq.war.{token, bridge, liquidity_controller, target_domain_arweave}` **null** | wARbridge is not deployed; the orchestrator HALTs `address-tbd` |

## Status (2026-08-19)

* SPINBRIDGE: proven on two anvils (30 e2e + SDK JS 12 + SDK Python live), CI green, **no public-network tx**.
  The xwAR family exists as config + a 12-dec anvil demo (`ASSET=xwar bash scripts/e2e-anvil.sh`).
* wARbridge: designed and audited, **not deployed** — no wAR, no pool, no controller address yet.
* SPINTRADE arliq: dry-run + validate-only; `python3 -m spintrade.middleware.arliq --once` HALTs `no-price`
  until a wAR pool exists — honest, because there is nothing to arbitrage yet.
* Base ARIO (`0x1387…EfFb6`) is a deprecated single-EOA wrapper; SPINTRADE only reports it. Kraken has no ARIO
  pair. Neither system trades ARIO.

## Non-goals

SPINBRIDGE will not grow CEX awareness, native-AR handling, or arbitrary message passing to serve this flow;
SPINTRADE will not grow attesters, minting or a relayer. If a future step needs "SPINBRIDGE knows about
Kraken", that is a design error — put it in SPINTRADE and call the SDK.

## THRUSTgate v3 (2026-10-16)
THRUSTgate v3 (`~/THRUSTCHAIN/thrustbridge`) uses SPINBRIDGE through two seams and changes neither contract:
- **The attester set signs as the THRUST DVN.** The same keys and the same M-of-N rule. A clean-room MIT DVN worker
  sits on the LayerZero v2 side.
- **`SpinXERC20` registers a second bridge.** A LayerZero v2 OApp lane goes through the normal xERC20 `setLimits`,
  so the attester lane and the LZ lane are capped independently.

SPINBRIDGE stays MIT and stays the attester rail. It still never learns about pools or fees.
