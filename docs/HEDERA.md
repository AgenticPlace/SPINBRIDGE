# SPINBRIDGE on Hedera (chain 296 testnet, 295 mainnet)

Status (2026-12-07): **not deployed on Hedera, and not rehearsed there.** Hedera testnet is a fifth testnet leg in
`deploy/spinbridge-testnet-legs.json`; the probe below is read-only. What follows is what the Drawbridge's
Hedera testnet work (AgenticPlace `bridge/drawbridge/FINDINGS.md`, findings 16 to 33) says a deploy here must
respect, checked against this repository's code.

## What the chain has (read 2026-12-07, no transaction)

| | testnet 296 (`https://testnet.hashio.io/api`) | mainnet 295 (`https://mainnet.hashio.io/api`) |
|---|---|---|
| Nick's CREATE2 proxy `0x4e59…956C` | present | present |
| Create3d factory (canonical runtime) | present | **absent** |
| `eth_getLogs` over 100 to 50,000 blocks, address filter | answered | answered |
| `eth_maxPriorityFeePerGas` | 0 | 0 |

So the bridge and the CREATE2 token factory can take their usual addresses on both. The Create3d token path
(`docs/TOKEN_DEPLOY.md`) works on 296 today and needs Create3d deployed first on 295.

## What differs from other EVM chains, and what it means here

| Hedera fact | Consequence for SPINBRIDGE |
|---|---|
| `ecrecover` recovers only ECDSA (secp256k1) keys. An account with an ED25519 key cannot produce a signature the bridge accepts. | **Every attester must be an ECDSA key.** `deliver` recovers signers with `ecrecover`; an ED25519 attester can never count toward the quorum. |
| An address that has never been used is a "hollow" account, created by its first credit. | A first delivery to a new recipient costs more gas than a later one (the Drawbridge measured 1,099,793 against 361,577 with an HTS token). Estimate each delivery; never reuse a figure. The relayer already estimates per delivery and adds 25 %. |
| HTS tokens need the receiver to be associated, and a transfer to an unassociated account bounces. | Does not apply: `SpinXERC20` is a plain ERC-20 contract, not an HTS token. A canonical token behind a lockbox **may** be an HTS token; then the lockbox must be associated before the first deposit, and that path is untested here. |
| `msg.value` is in tinybar (8 decimals); the JSON-RPC relay shows weibar (18). | Does not apply: no SPINBRIDGE function is payable. Gas prices from the relay are weibar and are used as they come. |
| 15,000,000 gas per transaction. | The heaviest delivery (32 of 32 signatures) uses 268,014 execution gas on the EVM (`test_gas_heaviestDelivery_32of32`). Deploys are one contract per transaction. Both fit. |
| No mempool: a transaction is accepted or refused at once, and there is no pending transaction to replace. | The relayer's `sendUntilMined` raises the fee on the same nonce when a transaction stays unmined. That path has not been run against Hedera; treat it as untested there. |
| The relay may return no code for some seconds after a deploy's receipt. | A deploy script that reads code straight after deploying can see none. Deploy with `--slow`, and re-run on a miss: every step is "deploy if missing". |
| Mirror-node log queries refuse a topic filter without a time range; the relay's `eth_getLogs` has its own limits. | The relayer reads logs in windows (`maxLogRange`, `docs/RELAYER.md`) and halves a refused window. |
| Sourcify is the verifier; Foundry 0.3.0's client calls Sourcify's retired v1 API. | Verify through Sourcify's v2 API directly. |
| An anvil fork of Hedera runs anvil's EVM, not Hedera's: none of the differences above are simulated. | A fork rehearsal proves addresses only. The first real evidence is a testnet deploy, which is the owner's step. |

## Before a Hedera leg is proposed

1. Attesters: ECDSA keys, funded on Hedera only if they also relay.
2. The owner: a contract account on Hedera, or `OWNER_IS_EOA=1` on purpose (`docs/DEPLOY.md`).
3. A testnet run of `send` and `deliver` both ways, with the gas of a first and a later delivery recorded.
4. `sendUntilMined` checked against the relay, or replaced by plain resubmission for this chain.
