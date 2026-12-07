# SPINBRIDGE — bridging technology map (research note, 2026-07-23)

> **Status 2026-08-19:** the decision this note ends on has been made and built — SPINBRIDGE is a
> validator-set (M-of-N attestation) bridge over an xERC20 token layer; see `ARCHITECTURE.md`. One
> claim below is corrected inline (§4: SCIEN·TIFIC does **not** use xERC20).
Sources: github.com/spintrade (228 repos), github.com/deltabridge (100 of 148 fetched — GitHub rate-limited the last 48).
Generated 2026-07-23. All figures from the GitHub API, not from memory.

---

## 0. Headline findings

- **spintrade: 225 of 228 repos are forks. Zero pushes after 2021.** (155 repos last pushed 2021, 36 in 2020, 25 in 2019.)
- **deltabridge: 99 of 100 are forks. Peak 2022, nothing after 2023.**
- Neither org contains an original bridge implementation. Both are *collections*.
- The single largest bridging family in spintrade is **Anyswap/Multichain — which is defunct.**
- deltabridge carries **Tornado Cash forks**, which are OFAC-sanctioned code.

---

## 1. spintrade — bridging-relevant inventory

| Family | Repos | Status |
|---|---|---|
| Anyswap / Multichain MPC | 8 — Anyswap-MPCNode, CrossChain-Bridge, CrossChain-Router, anyswap-crosschain, anyswap-frontend, multichain, multichain-1, Anyswap-bridgeList | **DEAD — do not build on** |
| Polkadot XCM / Substrate | 11 — cumulus, polkadot, moonbeam, moonbeam-uniswap, chainbridge-substrate, chainlink-polkadot, litentry-parachain, substrate-* | Moonbeam dies 2026-07-31 |
| Atomic swap / HTLC | 2 — bep3-smartcontracts (Binance BEP3), orion-atomic | Sound primitive, still valid |
| Wormhole | 2 — wormhole, magic-wormhole (note: magic-wormhole is a *file-transfer tool*, unrelated) | Live |
| Cosmos | 1 — cosmos-poly-module | Stale |
| Zilliqa | 1 — zilliqa-relayer | Relevant to your current deploy |
| DEX/AMM core | 13 | Not bridging |
| Oracle | 9 | Supporting |

## 2. deltabridge — bridging-relevant inventory

| Family | Repos | Status |
|---|---|---|
| Wormhole / Portal | 7 — wormhole, -examples, -icco, -nativeswap-example, -networks, -relayer-list, -token-list | Live, best-covered family here |
| AMB / OmniBridge (Gnosis) | 5 — omnibridge, omnibridge-nft, omnibridge-ui, omnibridge-nft-ui, tokenbridge-contracts | Live, GPL |
| Anyswap / Multichain | 4 — CrossChain-Bridge, Multichain-token, multichain, governance-crosschain-bridges | **DEAD** |
| Sygma (Substrate) | 3 — sygma-relayer, sygma-sdk, sygma-substrate-pallets | Live, LGPL-3.0 |
| Optimistic / intent | 2 — connext-bridge, synapse-web-bridge | UI forks only, not contracts |
| Cosmos / Gravity | 2 — gravity-bridge, cosmos-multisig-ui | Live |
| LayerZero | 1 — layer0 (endpoint-v1 examples) | v1 is superseded by v2 |
| ChainBridge | 1 | Deprecated upstream |
| Aggregator UIs | uni-bridge-spintrade, layerswapapp, squidexamples, liquidindex | UI/SDK only |
| **Tornado Cash** | 2 — tornado-onion, tornado-relayer | **OFAC-sanctioned** |
| Other | dss-teleport (MakerDAO), eth-to-bnc-bridge, darknode-sol (RenVM), bridge-v2, coinhippo-bridge | Mixed |

---

## 3. Coverage gaps vs. the live bridge landscape

Present in neither org, and all currently significant:

- Across (intent + optimistic settlement) — the reference design in 2026
- LI.FI contracts (Diamond aggregation) — only UI forks present
- Chainflip (native non-wrapped swaps, MIT)
- Everclear (Connext's successor — connext-bridge fork is the old UI)
- Socket-DL (message layer)
- Hyperlane (permissionless interchain)
- LayerZero v2 / Stargate v2 — only v1 examples present
- deBridge DLN
- ERC-7281 / xERC20 reference implementation

These were inventoried in `REFERENCE_SET.md` (the `bridges-sol.tar.gz` referenced at the time is not on this machine).

---

## 4. The Moonbeam question — xc-20 vs xERC20

These are two different things and the distinction decides what is salvageable.

**Moonbeam XC-20** (`moonbeam` fork, spintrade)
- ERC-20 *interface* over Substrate `pallet-assets`, with XCM as the transport.
- Depends on: the Polkadot relay chain, XCM, the assets pallet, and Moonbeam's precompiles (`xtokens`, `assets-erc20` at 0x0800...).
- **Not portable.** Strip XCM and the relay chain and nothing remains. There is no version of this that runs on a standalone EVM chain.
- Licence: Moonbeam runtime is **GPL-3.0**. Copyleft attaches to derivatives.

**xERC20 / ERC-7281** (Sovereign Bridged Tokens)
- Pure EVM standard. Token contract holds a per-bridge mint/burn allowance with rate limits; a Lockbox wraps an existing ERC-20 into its xERC20 form.
- Issuer keeps sovereignty: adding, throttling, or revoking a bridge is a token-level decision, not a bridge-level one.
- **This is the portable idea.** ~~and it is what SCIEN/TIFIC already uses~~ — **correction (2026-08-19):**
  the live SCIEN·TIFIC token (`0x99999923fAb5D50Df0F3b2F89a49d18EC82Bea79` on 1/10/8453/42161) is a
  fixed-supply, no-mint/no-burn ERC-20 (`totalSupply = 2^256-1`). It does not implement xERC20. Bridging
  it means: lockbox on the canonical chain wraps it 1:1 into an xERC20 (`SpinXERC20Lockbox`), then
  burn/mint the xERC20 everywhere else — which is exactly what SPINBRIDGE does.
- Reference implementation: `defi-wonderland/xERC20` (MIT). SPINBRIDGE ports the SPINTRADE
  implementation (`~/PYTHAI/spintrade/contracts/src/xerc20`, MIT) with two hardenings (see `SECURITY.md`).

If the goal is "take Moonbeam's method," the honest answer is that the transferable part is xERC20, which is not Moonbeam's and never was. XC-20 dies with the parachain.

---

## 5. Moonbeam shutdown — 8 days

Confirmed: Moonbeam ceases operations **2026-07-31**. GLMR migrates 1:1 to an ERC-20 on Base. Wormhole has stated Portal contributors cannot recover assets stranded after that date. Moonriver sunsets the same day.

Action items if anything of yours touches Moonbeam:
1. Enumerate deployed contracts on Moonbeam/Moonriver.
2. Withdraw any bridged assets (xcDOT, USDC, FRAX, ETH, GLMR) before 07-31.
3. Archive the chain state you care about now — RPC endpoints will not outlive the chain.
4. `spintrade/moonbeam` and `spintrade/moonbeam-uniswap` are 2021 forks; upstream has moved far. Re-fork from `moonbeam-foundation/moonbeam` before it is archived if the source matters to you.

---

## 6. Blockers to resolve before writing SPINBRIDGE code

**Multichain forks are radioactive.** Multichain/Anyswap collapsed in 2023 with roughly $126M drained and its CEO detained; the MPC key material was never accounted for. Twelve repos across both orgs descend from it. The MPC node design in `Anyswap-MPCNode` is the specific thing that failed. Delete, do not study.

**Tornado forks carry sanctions exposure.** `tornado-onion` and `tornado-relayer` sit in an org whose stated purpose is bridging. If SPINBRIDGE ever touches fiat rails, a CEX listing, or a US counterparty, sanctioned-code adjacency in the same GitHub org is a diligence finding. Move them out of deltabridge.

**Licence stack is incompatible with a proprietary product.** GPL-3.0 (Moonbeam, OmniBridge, tokenbridge-contracts), LGPL-3.0 (Sygma), GPL-2.0 (Uniswap v3-periphery), BUSL-1.1 (Across, Stargate, deBridge). Of everything mapped, only Chainflip and Connext are MIT and clean.

**376 forks is not an architecture.** Nothing here has been modified — 224 of 228 spintrade repos are unmodified forks with no commits of your own. The collection tells you what exists; it does not constitute a design. The design decision still to be made is the one from earlier: intent/relayer settlement vs. aggregation over other bridges. They share almost no code.

---

## 7. Suggested next step — DONE

**Chosen:** validator-set settlement + xERC20 token layer, clean-room MIT (`SpinBridge.sol`, `SpinXERC20*.sol`).
The original options for the record:

- **Intent + relayer** → read Across `SpokePool.sol` for the pattern, implement fresh (BUSL forbids forking it).
- **Validator set** → fork Chainflip (MIT), 62 contracts, 6.8k LOC.
- **Token-sovereign** → xERC20/ERC-7281 as the token layer, any messaging layer underneath.

For SPINBRIDGE on Zilliqa specifically, Zilliqa 2.0's native UCCB is a shorter path than porting a foreign bridge.

## 8. Non-EVM: a Stacks leg (2026-09-23)

Designed, not built: [`STACKS_LEG.md`](STACKS_LEG.md). Clarity 6 can check the existing EVM attesters'
EIP-712 signatures itself (`keccak256` + `secp256k1-recover?` + `secp256k1-decompress?`), so a Stacks leg
needs a v2 `Message` that can name a principal, and no second trust root. Swaps on Stacks, including routes
through Zest Stacks Swap, stay in SPINTRADE (`legs/stacks/contracts/spintrade-zest-route.clar`). The bridge
only delivers.

## 9. THRUSTgate v3: the in-house Stargate v2 fork (2026-10-16)

Planned in `~/THRUSTCHAIN/thrustbridge` (github.com/THRUSTCHAIN/thrustbridge, private). It forks Stargate v2 for
mainnet on its BUSL Change Date, 2027-02-01: the public-facing contracts are GPL-2.0-or-later, the server side is MIT.
Messages travel over LayerZero v2 with ≥3 required DVNs. One of them is the THRUST DVN, whose signer set is the
SPINBRIDGE attester set and whose daemon reuses `relayer/`. The xSCI/xwAR `SpinXERC20` families get a second,
separately capped LayerZero lane. The full map is in that repo's `docs/map/`: ORGS, LICENSES, EXPLOITS (2021→2026),
KNOWLEDGE, STARGATE-V2.
