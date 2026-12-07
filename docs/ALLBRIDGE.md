# Allbridge (allbridge-public) — Full Repository Review, Integration Guide & Bridge-Fork Architecture Reference for SPINBRIDGE

> Research note, kept for provenance. It reviews a third party's public repositories and documentation as they were
> read at the time; nothing in it was re-checked for this repository. SPINBRIDGE is clean-room MIT and copies code
> from none of the repositories reviewed here. See [`REFERENCE_SET.md`](REFERENCE_SET.md) and `../README.md`.

## TL;DR
- **The `allbridge-public` GitHub org has 14 repositories** (a public-facing mirror of the canonical `allbridge-io` org); the bridge-relevant ones are the JS SDK, REST API, EVM contracts, Soroban/Rust contracts, a master contract, a React example, and contract docs — the EVM contracts and Solidity sources are **MIT-licensed**, so they are legally forkable for SPINBRIDGE.
- **Allbridge Core (the current, maintained product) is a liquidity-pool + cross-chain-messaging bridge**, not lock-and-mint: each chain runs a single-asset pool that internally holds a virtual dollar asset (**vUsd**), a stable-swap converts the deposited stablecoin → vUsd on the source and vUsd → stablecoin on the destination, and a pluggable messenger (Allbridge's own 2-validator messenger, Wormhole, or Circle CCTP/LayerZero OFT) carries the value message. Allbridge Classic is the older lock/mint + wrapped-token bridge, still live but legacy.
- For SPINBRIDGE, the decision is architectural: **Allbridge's pool model is best for native stablecoin transfers with no wrapped assets but requires seeding liquidity on every chain and is vulnerable to stable-swap flash-loan manipulation** — Allbridge was exploited twice: ~$573,000 drained from BNB Chain USDT/BUSD pools on April 2, 2023 ($289,900 in BUSD + $290,900 in USDT, ~$465,000 later recovered via a white-hat return of 1,500 BNB), and ~$1.65M from Solana pools on July 20, 2026 (per CertiK/PeckShield; attacker used a $1.12M USDC flash loan from Kamino, Onchain Lens traced >$1.1M on-chain). xERC20/ERC-7281 and LayerZero OFT (burn/mint) avoid liquidity fragmentation and are better for a token you control (BANKON), while Wormhole/thirdweb give you generic messaging or routing without running your own validators.

---

## 1. Full Repository Inventory — github.com/orgs/allbridge-public/repositories

The org page states **"Allbridge has 14 repositories"** and lists 14. Note: `allbridge-public` is the public-facing org; the canonical/active org is `allbridge-io`, and Allbridge's own README cross-links to `allbridge-public` repos. Several docs/SDK repos exist in `allbridge-io` (e.g., `allbridge-core-docs`) that are the upstream of the public mirror.

### Core protocol / bridge contract repos
| Repo | URL | Purpose | Language | Activity |
|---|---|---|---|---|
| **allbridge-core-evm-contracts** | https://github.com/allbridge-public/allbridge-core-evm-contracts | "Most recent EVM and Tron version of Allbridge Core smart contracts" — Bridge, Pool, messengers; Hardhat + tronbox deploy scripts | TypeScript (Solidity contracts) | Updated Jan 2, 2026 |
| **allbridge-core-soroban-contracts** | https://github.com/allbridge-public/allbridge-core-soroban-contracts | Stellar/Soroban (Rust) implementation of Core bridge + pools | Rust | Updated Jan 2, 2026 |
| **allbridge-master-contract** | https://github.com/allbridge-public/allbridge-master-contract | Rust master contract (Soroban/non-EVM master orchestration) | Rust | Updated Mar 19, 2026 |
| **allbridge-proxy-contract-example** | https://github.com/allbridge-public/allbridge-proxy-contract-example | Example smart-contract proxy for integrating Core from another contract | Rust | Updated Jan 2, 2026 |

### SDKs / integration libraries
| Repo | URL | Purpose | Language | Activity |
|---|---|---|---|---|
| **allbridge-core-js-sdk** | https://github.com/allbridge-public/allbridge-core-js-sdk | Official JS/TS SDK (`@allbridge/bridge-core-sdk`) for browser/Node integration | TypeScript | Updated Aug 28, 2026 (2 stars, 3 forks — most active) |
| **allbridge-core-rest-api** | https://github.com/allbridge-public/allbridge-core-rest-api | Self-hostable REST wrapper around the SDK (Go; Docker image available) | Go | Updated Jul 21, 2026 |
| **sui-client-gen** | https://github.com/allbridge-public/sui-client-gen | Tool to generate TS SDKs for Sui Move smart contracts (Apache-2.0) | TypeScript | Updated Feb 27, 2026 |

### UI / example / frontend
| Repo | URL | Purpose | Language | Activity |
|---|---|---|---|---|
| **allbridge-example-react** | https://github.com/allbridge-public/allbridge-example-react | Small React demo app using the Core SDK | TypeScript | Updated Jan 23, 2026 |

### Docs
| Repo | URL | Purpose | Language | Activity |
|---|---|---|---|---|
| **allbridge-contract-docs** | https://github.com/allbridge-public/allbridge-contract-docs | Low-level contract/API docs (lock_id, token_source encoding, sign API) — largely Classic-era | Rust (docs) | Updated Jan 2, 2026 |

### Infra / tooling / forks (not bridge logic)
| Repo | URL | Purpose | Language | Activity |
|---|---|---|---|---|
| **rpc-gateway** | https://github.com/allbridge-public/rpc-gateway | RPC load-balancing gateway | Go | Updated Mar 31, 2026 |
| **go-httpbin** | https://github.com/allbridge-public/go-httpbin | Fork of httpbin (test tooling), MIT, 184 forks | Go | Updated Jan 19, 2026 |
| **pyclarity-values** | https://github.com/allbridge-public/pyclarity-values | Python helper for Stacks/Clarity values (MIT) | Python | Updated Jan 2, 2026 |
| **neon-evm** | https://github.com/allbridge-public/neon-evm | Fork of Neon EVM (Solana EVM) | Rust | Updated Jun 27, 2025 |
| **.github** | https://github.com/allbridge-public/.github | Org profile README | — | Updated Jan 2, 2026 |

**Related MCP/AI repos** (in `allbridge-io`, referenced from Allbridge's AI page): `allbridge-mcp`, `local-signer-mcp` — three MCP servers (Allbridge MCP, Allbridge Dev MCP, Local Signer MCP) for AI agents to plan/sign/broadcast bridge transfers across EVM, Solana, Tron, Algorand, Stacks, Soroban/Stellar, Sui, with keys staying on the user's machine. **This is directly relevant to the user's AgenticPlace/mindX agent work.**

---

## 2. Complete Integration Guide — Allbridge Core (current) vs Classic (legacy)

### Which to use
**Allbridge Core is the current, actively maintained product** and is the correct integration target. Allbridge Classic (first launched July 2021, ~$6.3B lifetime volume) still runs but is legacy — it uses wrapped tokens and lock/mint. Core launched June 2022 and focuses on native stablecoin swaps.

### Core architecture (liquidity-pool + messaging, not lock-mint)
1. Each supported chain has a **single-asset liquidity pool** (USDT or USDC depending on chain). Internally each pool also tracks a **vUsd** virtual balance, forming a virtual two-asset stable-swap pair.
2. On send: the stablecoin enters the source pool → stable-swap into **vUsd** → the vUsd amount is the value carried cross-chain.
3. A **messaging protocol** carries a compact message (vUsd amount, destination chain+token, recipient, optional extra gas).
4. On the destination chain, the pool swaps **vUsd → local stablecoin** and releases native tokens to the recipient.
5. Pools rebalance economically via price (imbalanced pools offer arbitrage premiums) rather than manual rebalancing. LPs earn 80% of fees.

Only **one transaction on the source chain** is needed (unlike Classic's 2-transaction send/receive model).

### Messengers (pluggable — this is the key modular design)
- **Allbridge messenger** — Allbridge's own protocol, only 2 validators, cheaper/faster, supports all chains including Tron.
- **Wormhole** — 19-Guardian network, more decentralized, now the **default** for mutually supported chains; does not support Tron.
- **CCTP (Circle)** — native USDC burn/mint, no LP pool needed, flat 0.1% fee, EVM chains + Solana/Sui.
- **LayerZero OFT** — for assets with native OFT standard (e.g., USDT0).

The SDK enum is `MessengerProtocol { None, Allbridge, Wormhole }` on-chain; the SDK-level enum `Messenger` exposes `ALLBRIDGE`, `WORMHOLE`, `CCTP`.

### Fees
Pool routes: **0.3% total** LP fee (0.15% source + 0.15% destination), 80% to LPs, 20% to governance; plus a fixed relayer/gas fee paid in source gas token, independent of amount. CCTP/OFT routes: flat **0.1%**, no LP fee, no price impact.

### Supported chains (Core, as of 2026)
EVM: Ethereum, BNB Chain, Polygon, Arbitrum, Avalanche, Base, Celo, Optimism (OP Mainnet), Linea, Unichain, Sonic. Non-EVM: Tron, Solana, Stellar (Soroban), Sui, Stacks, **Algorand** (added Jan 16, 2026 — native USDC via ASA, Pera/Lute wallets, ASA opt-in required, ~0.1 ALGO per asset). Main assets: USDT, USDC (plus USDe, USDCx on some chains). Chain IDs are Allbridge-internal (Ethereum=1, BNB=2, Tron=3, Solana=4, Polygon=5, Arbitrum=6, Stellar=7, Avalanche=8, Base=9, OP=10, Celo=11, Sonic=12, Sui=13, Unichain=14, Algorand=15, Stacks=16, Linea=17).

### SDK usage basics (`@allbridge/bridge-core-sdk`, latest v3.30.0)
```ts
import { AllbridgeCoreSdk, nodeRpcUrlsDefault, ChainSymbol, Messenger } from "@allbridge/bridge-core-sdk";
const sdk = new AllbridgeCoreSdk({ ...nodeRpcUrlsDefault, ETH: "your-eth-rpc" });
const chains = await sdk.chainDetailsMap();                 // supported chains/tokens, incl. bridgeAddress
const sourceToken = chains[ChainSymbol.ETH].tokens.find(t => t.symbol === "USDC");
const destinationToken = chains[ChainSymbol.POL].tokens.find(t => t.symbol === "USDC");
// approve if needed
const allowance = await sdk.bridge.checkAllowance({ token: sourceToken, owner: fromAddress, amount });
if (!allowance) { const approveTx = await sdk.bridge.rawTxBuilder.approve({ token: sourceToken, owner: fromAddress }); /* send */ }
// build + send
const rawTx = await sdk.bridge.rawTxBuilder.send({
  amount: "1.01", fromAccountAddress: fromAddress, toAccountAddress: toAddress,
  sourceToken, destinationToken, messenger: Messenger.ALLBRIDGE });
```
`BridgeService` interface: `rawTxBuilder`, `approve`, `checkAllowance`, `getAllowance`, `send`. Also: `getAmountToBeReceived`, `getAverageTransferTime(src, dst, messenger)` (returns null if messenger unsupported for the route), Liquidity Pool operations, transaction status polling. Utilities for extra-gas, amount/fee calc. REST API mirrors this (self-host via Docker; endpoints like `/gas/fee`, `/check/allowance`, `/raw/approve`, `/raw/bridge`).

### Smart-contract interfaces (EVM Core `Bridge` — verified MIT source, Solidity 0.8.18)
On-chain `contract Bridge is Router, MessengerGateway, GasUsage`. Key functions (verbatim from Etherscan verified source, `0x609c690e...`):
```solidity
function swapAndBridge(bytes32 token, uint amount, bytes32 recipient, uint destinationChainId,
    bytes32 receiveToken, uint nonce, MessengerProtocol messenger, uint feeTokenAmount) external payable;
function receiveTokens(uint amount, bytes32 recipient, uint sourceChainId, bytes32 receiveToken,
    uint nonce, MessengerProtocol messenger, uint receiveAmountMin) external payable;
function swap(uint amount, bytes32 token, bytes32 receiveToken, address recipient, uint receiveAmountMin) external;
function registerBridge(uint chainId_, bytes32 bridgeAddress) external;
function addBridgeToken(uint chainId_, bytes32 tokenAddress) external;
function hashMessage(uint amount, bytes32 recipient, uint sourceChainId, uint destinationChainId,
    bytes32 receiveToken, uint nonce, MessengerProtocol messenger) public pure returns (bytes32);
// admin: addPool(Pool, bytes32 token), getBridgingCostInTokens(...), startSwap/stopSwap, setRebalancer, etc.
enum MessengerProtocol { None, Allbridge, Wormhole }
```
`Pool` contract (`contract Pool is RewardManager`, MIT, is itself an ERC20 LP token; `SYSTEM_PRECISION = 3`):
```solidity
function deposit(uint amount) external;
function withdraw(uint amountLp) external;
function swapToVUsd(address user, uint amount, bool zeroFee) external onlyRouter validateBalanceRatio returns (uint);
function swapFromVUsd(address user, uint amount, uint receiveAmountMin, bool zeroFee) external onlyRouter validateBalanceRatio returns (uint);
// getY(uint x) view, getPrice() view, adjustTotalLpAmount(), claimRewards(), setFeeShare(uint16), setRouter(address)
// events: SwappedToVUsd(...), SwappedFromVUsd(...)
```
Note `swapToVUsd`/`swapFromVUsd` are `onlyRouter` (callable only by the Bridge) and guarded by `validateBalanceRatio`. Classic-era low-level contract encoding (lock_id, token_source 4-byte chain IDs, 32-byte recipient, sign API) is documented in `allbridge-contract-docs`.

### Developer documentation URLs
- Core docs home: https://docs-core.allbridge.io/
- How it works: https://docs-core.allbridge.io/product/how-does-allbridge-core-work
- Messaging protocols: https://docs-core.allbridge.io/product/how-does-allbridge-core-work/messaging-protocols
- Contracts: https://docs-core.allbridge.io/product/how-does-allbridge-core-work/allbridge-core-contracts
- SDK get started / guides: https://docs-core.allbridge.io/sdk/get-started , https://docs-core.allbridge.io/sdk/guides
- Send/Swap guides: https://docs-core.allbridge.io/sdk/guides/general/send , .../solana/swap
- SDK TypeDoc: https://bridge-core-sdk.web.app
- Classic docs: https://docs.allbridge.io/ ; Classic contracts: https://docs.allbridge.io/allbridge-overview/bridge-contracts

---

## 3. Hypertext URL Map (reference index)

**GitHub — allbridge-public (public mirror)**
- Org: https://github.com/allbridge-public — Repos: https://github.com/orgs/allbridge-public/repositories
- JS SDK: https://github.com/allbridge-public/allbridge-core-js-sdk
- REST API: https://github.com/allbridge-public/allbridge-core-rest-api
- EVM contracts: https://github.com/allbridge-public/allbridge-core-evm-contracts
- Soroban contracts: https://github.com/allbridge-public/allbridge-core-soroban-contracts
- Master contract: https://github.com/allbridge-public/allbridge-master-contract
- Proxy contract example: https://github.com/allbridge-public/allbridge-proxy-contract-example
- Contract docs: https://github.com/allbridge-public/allbridge-contract-docs
- React example: https://github.com/allbridge-public/allbridge-example-react
- sui-client-gen: https://github.com/allbridge-public/sui-client-gen

**GitHub — allbridge-io (canonical/upstream)**
- Org: https://github.com/allbridge-io — Core docs repo: https://github.com/allbridge-io/allbridge-core-docs
- MCP servers: allbridge-mcp, local-signer-mcp (see https://allbridge.io/ai/)

**Docs / portals**: https://docs-core.allbridge.io/ , https://docs.allbridge.io/ , SDK TypeDoc https://bridge-core-sdk.web.app , integration blog https://allbridge.io/blog/core/integration/
**Apps**: https://core.allbridge.io/ (Core), https://app.allbridge.io/ (Classic)
**Packages**: npm `@allbridge/bridge-core-sdk` — https://www.npmjs.com/package/@allbridge/bridge-core-sdk
**Explorers used for verification**: etherscan.io, bscscan.com, polygonscan.com, arbiscan.io, snowtrace.io, basescan.org, optimistic.etherscan.io, celoscan.io, sonicscan.org, uniscan.xyz, lineascan.build, tronscan.io, explorer.solana.com / solscan.io, stellar.expert, suiscan.xyz, explorer.perawallet.app (Algorand), explorer.hiro.so (Stacks)

---

## 4. Live Bridge Contract Addresses

### Allbridge Core — Main Bridge Contracts (source: official docs https://docs-core.allbridge.io/.../allbridge-core-contracts, each links to the respective explorer)
| Chain | Internal ID | Bridge contract |
|---|---|---|
| Ethereum | 1 | `0x609c690e8F7D68a59885c9132e812eEbDaAf0c9e` (Etherscan, verified, MIT) |
| BNB Chain | 2 | `0x3C4FA639c8D7E65c603145adaD8bD12F2358312f` |
| Tron | 3 | `TAuErcuAtU6BPt6YwL51JZ4RpDCPQASCU2` |
| Solana | 4 | `BrdgN2RPzEMWF96ZbnnJaUtQDQx7VRXYaHHbYCBvceWB` |
| Polygon | 5 | `0x7775d63836987f444E2F14AA0fA2602204D7D3E0` |
| Arbitrum | 6 | `0x9Ce3447B58D58e8602B7306316A5fF011B92d189` |
| Stellar | 7 | `CBQ6GW7QCFFE252QEVENUNG45KYHHBRO4IZIWFJOXEFANHPQUXX5NFWV` |
| Avalanche | 8 | `0x9068E1C28941D0A680197Cc03be8aFe27ccaeea9` |
| Base | 9 | `0x001E3f136c2f804854581Da55Ad7660a2b35DEf7` |
| OP Mainnet | 10 | `0x97E5BF5068eA6a9604Ee25851e6c9780Ff50d5ab` |
| Celo | 11 | `0x80858f5F8EFD2Ab6485Aba1A0B9557ED46C6ba0e` |
| Sonic | 12 | `0x801217549ab4b0860bb506b1cbff90f42819a116` |
| Sui | 13 | `0x83d6f864a6b0f16898376b486699aa6321eb6466d1daf6a2e3764a51908fe99d` |
| Unichain | 14 | `0x782e918ED2b3d161e90c5E154fed3E93D705C598` |
| Algorand | 15 | `KB2YJBRULWSHID77HLX4XKATV7CR56AQD7UCDXJQOXGA2BIXTD7JLKGRRU` |
| Stacks | 16 | `SPN9GJ5CK3F3X4NPR7FNEQ72TAAHA0EGB9A7DEG5.bridge` |
| Linea | 17 | `0xf3Dd9d692A9b4Df331E3bb1C8f322BA0B299B907` |

### Core — Liquidity Pools (selected, official docs)
Ethereum USDC `0xa7062bbA94c91d565Ae33B893Ab5dFAF1Fc57C4d`, USDT `0x7DBF07Ad92Ed4e26D5511b4F285508eBF174135D` (both verified MIT on Etherscan); Arbitrum USDC `0x690e66fc0F8be8964d40e55EdE6aEBdfcB8A21Df`, USDT `0x47235cB71107CC66B12aF6f8b8a9260ea38472c7`; BNB USDT `0xf833afA46fCD100e62365a0fDb0734b7c4537811`, USDC `0x731822532CbC1c7C48462c9e5Dc0c04A1Ff29953`; Base USDC `0xDA6bb1ec3BaBA68B26bEa0508d6f81c9ec5e96d5`; Polygon USDC `0x4C42DfDBb8Ad654b42F66E0bD4dbdC71B52EB0A6`, USDT `0x0394c4f17738A10096510832beaB89a9DD090791`; Solana USDC `G6Qo3WW7RbWpSmACAocTBVgx6JW5kgRpUhABphEoDMfP`; Tron USDT `TAC21biCBL9agjuUyzd4gZr356zRgJq61b`; Algorand USDC `3Z4IGPCUEH6SSWPLJHKHN4WE2VTTEISBXL454VBT7QUWBFC3RYKOZ57AXA`; Stellar USDC `CAOTMWRKNMV5GWSVOMWCTCM5ZZFEQFUSWNLCZXA2KAXD4YG5A4DIPNFT`. (Full list incl. Avalanche, Celo, Linea, OP, Sonic, Sui, Unichain, Stacks in the docs contracts page.)

### Core — CCTP interface contracts (official docs)
Ethereum `0xC51397b75B783E31469bFaADE79913F3f82210d6`; Arbitrum `0x23e1aec13c92158643cf2aa17e155d27a792ccdb`; Avalanche `0x65dE05Fccce36Ce7FdDd668Ef4348D9e933B57Ff`; Base `0x1eFE2C85989D97fEBbD0743cdd79B9F0826314f6`; OP `0x08391edF36f41f05d27A1e0fD7a29448417C1CD0`; Polygon `0x710282BfeB554Ed0A34dFaD061C7c343221AC82C`; Solana `CctpV8uRiXws7KZxpUXfPWy9BhCiWaeBRzsJgELvQKvu`; Sui `0xf68268c3...17510af`. CCTP v2 + OFT interface contracts also listed in docs.

### Allbridge Classic — Bridge contracts (source: official Classic docs https://docs.allbridge.io/allbridge-overview/bridge-contracts)
EVM (same address on BNB/Celo/Ethereum/Polygon): `0xD5D6B2f2D7a7506C49Bb0cb6FB39a67F065d6FC4`; Solana Program `BBbD1WSjbHKfyE3TSFWF6vx1JV51c8msKSQy4ess6pXp`; Stacks `SP3Y2ZSH8P7D50B0VBTSX11S7XSG24M1VB9YFQA4K.bridge` (legacy `SP31MH65V85NDTM30FJBKP4JNC39HR1ZX3CRW9Z97.bridge`); Stellar `GALLBRBQHAPW5FOVXXHYWR6J4ZDAQ35BMSNADYGBW25VOUHUYRZM4XIL`; XRPL `r4w1LrneWZqX5RrgFPx2gto66dwo2Zymqy`. Stellar uses a separate validation model (Ultra Stellar as a second signer) with its own contract set.

**Provenance flag:** All Core and Classic addresses above are sourced from **official Allbridge documentation pages** (which themselves link to the block explorers). The Ethereum Core Bridge `0x609c690e...` and the Ethereum Pool contracts were **independently confirmed as verified MIT source on Etherscan**. Historic (exploited) 2023 BNB pool/bridge addresses (BUSD/vUSD pool `0x179aad597399b9ae078acfe2b746c09117799ca0`, USDT/vUSD pool `0xb19cd6ab3890f18b662904fd7a40c003703d2554`, bridge `0x7E6c2522fEE4E74A0182B9C6159048361BC3260A`) and a legacy 2022 Ethereum Bridge (`0xa314330482f325D38A83B492EF6B006224a3bea9`, older enum with a `LayerZero` member and `uint8 chainId`) are **inferred from third-party incident reports / older deployments** and should NOT be used as current references. Always re-verify against the live docs page before forking, since Allbridge redeployed contracts after its security incident and L2BEAT has flagged that some bridge contracts remain unverified.

---

## 5. In-House Bridge Design Guidance for SPINBRIDGE

### What Allbridge's model actually gives you
Allbridge Core is a **liquidity-pool + generic-messaging** hybrid. To reproduce it you need, per chain: (a) a `Bridge/Router` contract that encodes/decodes messages and calls pools; (b) one `Pool` per asset holding real stablecoin + virtual `vUsd`, implementing a stable-swap invariant (`swapToVUsd`/`swapFromVUsd`, `onlyRouter`-gated); (c) a `Messenger` abstraction with at least one transport (your own validator set) and ideally a decentralized fallback (Wormhole); (d) off-chain relayers that submit message + original payload (Allbridge hashes messages and replaces the first 2 bytes with source/dest chain indicators to save gas, pushing data-availability onto relayers); (e) a gas oracle + extra-gas top-up mechanism. The MIT license on the EVM/Solidity sources means you can fork `Bridge.sol` and `Pool.sol` directly.

### The models, compared (for the SPINBRIDGE/BANKON decision)
| Model | Mechanism | Liquidity | Trust root | Best for | Key risk |
|---|---|---|---|---|---|
| **Allbridge Core (pool + msg)** | stable-swap to vUsd + message; native token out | You must seed pools on every chain | Messenger validators (Allbridge=2, or Wormhole=19) | Native stablecoin UX, no wrapped assets, multi-VM (EVM+Solana+Tron+Stellar+Algorand) | Stable-swap flash-loan manipulation; fragmented/finite pool depth; small validator set |
| **Lock-and-mint (Wormhole WTT / Classic)** | lock on source, mint wrapped on dest | None needed | Guardian/validator signatures (VAA) | Arbitrary tokens, broad chain coverage | Wrapped-asset fragmentation; custody honeypot |
| **Burn-and-mint / OFT (LayerZero)** | burn on source, mint on dest; unified supply | None; no slippage | DVNs (configurable) + executor | A token you control across chains | You must own mint authority; per-app security config |
| **xERC20 / ERC-7281** | issuer-allowlisted bridges mint/burn with per-bridge rate limits; Lockbox wraps legacy ERC-20 | None; unified fungible supply | Token issuer + allowlisted bridges | Sovereign token (BANKON) that stays fungible & rate-limited across bridges | Requires token-contract control + governance; migration coordination |
| **CCTP (Circle)** | native USDC burn/mint attestation | None | Circle attestation service | Native USDC routes only | Centralized attester; USDC-only |
| **thirdweb Universal Bridge** | routing/aggregation over existing bridges + DEXs, fiat on-ramp, fallback routing | Uses others' liquidity | Underlying providers | Fast payment/onramp UX, EVM-first, dev fee-sharing | Not your own security; EVM-centric |
| **Moonbeam xERC-based / GLMR→Base** | GLMR migrating 1:1 to native ERC-20 on Base via official bridge | — | Moonbeam/Wormhole | (Sunsetting) | **Moonbeam shuts down July 31, 2026** — treat as prior art to absorb, not a live dependency |

**Historical bridge-hack context (why the trust model matters):** Ronin Bridge (Mar 23, 2022) lost 173,600 ETH + 25.5M USDC ≈ **$624M** (FBI attributed to Lazarus Group, via 5-of-9 validator key compromise); Wormhole (Feb 2, 2022) lost 120,000 wrapped ETH ≈ **$326M** (contract signature-verification bug); Nomad lost ~$190M. Each exploited a different trust assumption — validator-key custody, wrapped-mint verification, and message replay respectively.

### Recommendation for SPINBRIDGE (staged)
1. **For BANKON/BONAFIDE (a token you fully control):** adopt **xERC20/ERC-7281** as the native cross-chain token standard — it keeps supply unified and fungible, lets you allowlist SPINBRIDGE (and any fallback bridge) with per-bridge rate limits (a direct mitigation against the flash-loan/mint-abuse class that hit Allbridge and Multichain), and needs no seeded liquidity. Pair it with a Lockbox on the canonical chain for any already-circulating supply. Since your stack targets EVM + Algorand, note xERC20 is EVM-native; on Algorand you'll implement the equivalent mint/burn-with-rate-limit logic in an ASA-controlling app (the Allbridge Algorand/`allbridge-master-contract` Rust code and GoPlausible x402-avm patterns are useful references).
2. **For third-party stablecoin transfers (USDC/USDT) into/out of SPINTRADE:** fork Allbridge Core's **MIT-licensed pool+messenger design** OR simply route through CCTP (USDC) / an OFT — avoid maintaining deep pools unless you have LP capital. If you do fork the pool model, **fix the single-most-important Allbridge weakness: enforce one asset per chain / disallow same-transaction deposit+swap+withdraw, and add a `validateBalanceRatio`-style guard plus per-block rate limits**, because Allbridge's repeated exploits (~$573K on BNB Chain in April 2023, ~$1.65M on Solana in July 2026 via a $1.12M Kamino flash loan) came precisely from stable-swap ratio manipulation in multi-stablecoin pools via flash loans — a fix they announced ("one asset per chain") after 2023 but failed to apply to the Solana USDC/USDT pool.
3. **For the messaging layer:** don't build your own 2-validator messenger as the only transport (that is Allbridge's weakest trust assumption). Use **Wormhole** (or LayerZero DVNs — noting DVN mis-configuration risk, e.g., a 1-of-1 verifier setup) as the decentralized default and keep a lightweight in-house messenger only as an optional cheap path, exactly as Allbridge structures its pluggable `MessengerProtocol` enum.
4. **For UX/onramp and agent flows:** wrap the above behind a thirdweb-Universal-Bridge-style router for best-route selection, and expose the **MCP-server pattern** (Allbridge already ships `allbridge-mcp` / `local-signer-mcp` with keys staying local) so your AgenticPlace/mindX agents can plan/sign/track SPINBRIDGE transfers.
5. **Absorb Moonbeam's tech before July 31, 2026:** Moonbeam's parachain ceases operations July 31, 2026; GLMR migrates 1:1 to a native ERC-20 on Base (new address `0xb3846fd356c2149ee8d30b0449088dc74e265459`), with Moonbeam relaunching as an AI-agent-focused "Moonbeam Protocol." Wormhole has confirmed the shutdown and warned that "contributors to Portal and Wormhole will not be able to assist in recovering any assets stored on that chain" after the deadline. Its xERC20-style migration/Lockbox pattern and xcm/Wormhole integration are prior art — extract them now, as the chain (and any live dependency) disappears after the deadline.

**Benchmarks that would change the recommendation:** if SPINBRIDGE will carry >$5–10M single transfers, pool depth and price impact make the Allbridge pool model unattractive vs. CCTP/OFT; if you cannot secure mint authority over BANKON on all target chains, xERC20 is infeasible and you fall back to lock-and-mint with a Wormhole/LayerZero verifier; if you require Tron or non-EVM VMs that Wormhole doesn't cover, Allbridge's own messenger becomes necessary despite its weaker trust model.

---

## 6. Licensing

- **EVM contracts / Solidity sources (`Bridge.sol`, `Pool.sol`)**: **MIT** — confirmed both via `// SPDX-License-Identifier: MIT` headers and Etherscan's "License: MIT" on the verified mainnet Bridge (`0x609c690e...`) and Pool contracts, mirrored across OP/Polygon/BSC/Sonic deployments. **Forkable for SPINBRIDGE.**
- **sui-client-gen**: **Apache License 2.0** (permissive).
- **go-httpbin**: **MIT**. **pyclarity-values**: **MIT**.
- **allbridge-core-js-sdk**: license **not verbatim-confirmed** from a repo LICENSE badge in this research — verify the `package.json` `"license"` field / repo `LICENSE` before redistributing. (SDK is publicly published on npm.)
- **allbridge-core-soroban-contracts** and **allbridge-master-contract** (Rust): license **not verbatim-confirmed** (no license badge surfaced) — check each repo's `LICENSE`/`Cargo.toml` directly before forking.
- **rpc-gateway**, **neon-evm**: marked "Other" license on the org listing (neon-evm is a downstream fork of Neon EVM, likely inherits its upstream license — verify).

**Caveat on forking:** MIT permits forking/modification/commercial use with attribution and license retention. But (a) verify the exact `LICENSE` file per repo, not just SPDX headers, for the non-EVM repos; (b) audited code that is MIT-licensed does **not** transfer the audit — a fork is unaudited; (c) L2BEAT has flagged some Allbridge bridge contracts as unverified on-chain, and Allbridge redeployed after its incident, so match the repo commit to the live deployed bytecode you intend to reference.

---

### Source-quality & conflict notes
- Chain counts differ by source/date: docs say Core spans ~11 EVM + several non-EVM chains; older third-party pieces (LI.FI) cite "7 chains / 11 pools" — the docs contracts table (17 internal chain IDs) is the most current and authoritative.
- "0.3% fee" is consistently stated across docs, DefiLlama, and Allbridge's own pages; CCTP/OFT routes are 0.1%.
- The July 2026 exploit loss is reported as ~$1.65M by PeckShield/CertiK (via The Block/Cointelegraph/Decrypt), while Onchain Lens traced ~$1.1M on-chain; Allbridge has not published a reconciliation, so treat the loss as "~$1.1–1.65M." The 2023 BNB exploit is ~$573K ($289,900 BUSD + $290,900 USDT), with ~$465K (1,500 BNB) later returned by the attacker as a white-hat bounty.
- `allbridgecores.github.io` / `allbridge-site.github.io` are unofficial fan/SEO pages; used only for corroboration, not as primary sources.
- The subagent could not fetch GitHub raw `Bridge.sol`/`Pool.sol` (fetch restriction), so the verbatim function signatures were taken from Etherscan's "Exact Match" verified source, which is byte-for-byte identical to the deployed bytecode.