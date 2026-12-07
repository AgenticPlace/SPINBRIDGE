# SPINBRIDGE — attester / relayer

`relayer/` is the off-chain half. It is **dry-run by default**, keys live **only in env**, and the
decision logic is a pure module with its own tests.

```
relayer/
  ethers.mjs        resolve ethers v6 (vendored UMD / $SPINBRIDGE_ETHERS / npm) — no CDN
  relay-logic.mjs   PURE: TYPES, domainFor, digest, opIdOf, normalizeMessage, sortAndDedupSigs,
                    selectQuorum, planDeliver, validateConfig, nextCursor
  relayer.mjs       orchestrator: --role attester|relayer|both, --once, --live, CONFIG=path
  attester.mjs      == relayer.mjs --role attester
  selftest.mjs      40 checks incl. the digest/opId vectors pinned in the forge tests
  config.example.json
```

## Roles

* **attester** — scans each configured chain's `SpinBridge.Sent` events (from `fromBlock`, honouring
  `confirmations`), verifies the destination would accept the message (peer, route, dstBridge, not yet
  delivered), reads the destination's `attesterEpoch`, checks `hashMessage` on-chain equals the local
  digest, and signs the typed data with every key in `SPINBRIDGE_ATTESTER_PKS` (or account in
  `SPINBRIDGE_ATTESTER_ACCOUNTS`) that *is* an attester
  on that destination. Signatures are appended to the pool in the state file. Every pass it also
  **re-attests** any pooled, undelivered message whose destination epoch moved (rotation recovery).
* **relayer** — for every pooled opId with ≥ `threshold` signatures under the current epoch, runs
  `planDeliver` (the same checks `deliver` makes, so it never wastes gas), preflights with `eth_call`,
  and — only with `--live` — submits `deliver` signed by `SPINBRIDGE_RELAYER_PK` (or sent from `SPINBRIDGE_RELAYER_ACCOUNT`). Anyone can relay.

Run them in one process (`--role both`, the e2e does this) or as separate processes/operators sharing
the pool file through whatever transport you like — the relayer only needs `{message, epoch, sigs}`.

## Config (`config.json`, copy from the example)

```json
{ "threshold": 2, "pollIntervalMs": 2000, "confirmations": 0, "stateFile": "./state.json",
  "chains": [ { "chainId": 31337, "name": "anvil-a", "rpc": "http://127.0.0.1:8545", "bridge": "0x…", "fromBlock": 0 },
              { "chainId": 31338, "name": "anvil-b", "rpc": "http://127.0.0.1:8546", "bridge": "0x…", "fromBlock": 0 } ] }
```
`validateConfig` rejects duplicate chain ids, non-http RPCs, bad bridge addresses, and **any key field**.

## Reading logs from a public rpc

Public endpoints cap `eth_getLogs`: Base Sepolia's public rpc answers 200 blocks at most (HTTP 413 above), others cap
by time or by result size. The attester therefore reads in windows: 2,000 blocks by default, or a chain's
`"maxLogRange": 200`. A refused window is halved and retried; an rpc that names its cap ("limited to a 200 range") is
taken at its word. At most 40 calls per chain per pass, so a relayer that was down for a day catches up over several
passes. The cursor moves only as far as was read: no block is skipped and none is counted as read after a failure.

## Usage

```bash
node relayer/selftest.mjs                                                       # pure logic
CONFIG=./relayer/config.json node relayer/relayer.mjs --once                    # dry-run one pass
SPINBRIDGE_ATTESTER_PKS=0x..,0x.. node relayer/relayer.mjs --role attester       # sign only
SPINBRIDGE_RELAYER_PK=0x.. node relayer/relayer.mjs --role relayer --live        # submit deliveries
```

## Signing without a key in the process

The relayer can sign two ways. Give it keys (`…_PKS`, `…_PK`), or give it **addresses only** and let the node
at each chain's `rpc` sign:

| env | what the node is asked | 
|---|---|
| `SPINBRIDGE_ATTESTER_ACCOUNTS=0x..,0x..` | `eth_signTypedData_v4`, on the destination chain's rpc |
| `SPINBRIDGE_RELAYER_ACCOUNT=0x..` | `eth_sendTransaction`, on the destination chain's rpc |

Every signature a node returns is recovered here and must be the named account's, or it is not pooled.
The rpc must hold the account: a local anvil does, a public rpc does not.

**This is how every local run in this repository signs, and why no private key is written in it.** Anvil's
dev keys are public knowledge: anyone who starts anvil has them, so a file has no reason to carry them.
The scripts name accounts by index and anvil signs for its own:

```bash
. scripts/anvil-accounts.sh && anvil_accounts http://127.0.0.1:8545        # ACC[0..9], read from the node
forge script … --unlocked --sender "${ACC[0]}" --slow --broadcast   # --slow: in nonce order, or anvil can hang
cast send … --unlocked --from "${ACC[1]}"
SPINBRIDGE_ATTESTER_ACCOUNTS="${ACC[5]},${ACC[6]},${ACC[7]}" SPINBRIDGE_RELAYER_ACCOUNT="${ACC[3]}" \
  node relayer/relayer.mjs --once --role both --live
```
In JavaScript: `await provider.getSigner(address)`. `node scripts/no-keys.mjs` (release gate, CI) fails the
build if a dev key, or any key beside its own address, is written in the tree.

## Gas: the petrolstation, caps, and deliveries that land

**Diagnostics.** With `"petrolstation": "http://127.0.0.1:4029/petrolstation/latest.json"` in the config, every
pass logs each chain's live gas and block time. The petrolstation is DeltaVerse `services/petrolstation`.

**A cap.** A chain's `"maxGasGwei": 30` makes deliveries there **wait** while gas is above it. They stay pooled and
are never dropped. Missing gas data never blocks a delivery.

**Deliveries that land** (`relayer/send.mjs`):
- Every version carries the **same explicit gas limit: the estimate +25 %** (`withHeadroom`). SpinXERC20's rate
  limits store `block.timestamp` on each mint and burn, so a call estimated in one second and mined in the next can
  need more gas than estimated. With the bare estimate, about one send in six ran out of gas. Unused gas is not
  charged. The JS SDK's `send()` and the e2e do the same.
- `deliver` goes out at the node's fees and is watched for ~6 blocks (the petrolstation's block time; never under
  10 s).
- If it isn't mined, it is **replaced with the same nonce at +15 %**, never past the cap, up to 4 times. Only one
  version can land.
- If none lands in the pass, its `{nonce, hashes, fees}` go into the state file's `pending`, and the next pass
  **resumes that nonce** instead of sending a second delivery.
- Tested on anvil with mining off (`node relayer/send.anvil.mjs`, in CI): a stuck delivery is replaced and exactly
  one lands, the cap stops the climb, and a resume uses no second nonce.

Notes: providers use `cacheTimeout: -1` (instamine chains outrun ethers' 250 ms perform cache); the
state file is written atomically; `deliveredSeen`/`delivered` entries stop re-processing.
