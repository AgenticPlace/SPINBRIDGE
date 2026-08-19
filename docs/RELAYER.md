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
  digest, and signs the typed data with every key in `SPINBRIDGE_ATTESTER_PKS` that *is* an attester
  on that destination. Signatures are appended to the pool in the state file. Every pass it also
  **re-attests** any pooled, undelivered message whose destination epoch moved (rotation recovery).
* **relayer** — for every pooled opId with ≥ `threshold` signatures under the current epoch, runs
  `planDeliver` (the same checks `deliver` makes, so it never wastes gas), preflights with `eth_call`,
  and — only with `--live` — submits `deliver` signed by `SPINBRIDGE_RELAYER_PK`. Anyone can relay.

Run them in one process (`--role both`, the e2e does this) or as separate processes/operators sharing
the pool file through whatever transport you like — the relayer only needs `{message, epoch, sigs}`.

## Config (`config.json`, copy from the example)

```json
{ "threshold": 2, "pollIntervalMs": 2000, "confirmations": 0, "stateFile": "./state.json",
  "chains": [ { "chainId": 31337, "name": "anvil-a", "rpc": "http://127.0.0.1:8545", "bridge": "0x…", "fromBlock": 0 },
              { "chainId": 31338, "name": "anvil-b", "rpc": "http://127.0.0.1:8546", "bridge": "0x…", "fromBlock": 0 } ] }
```
`validateConfig` rejects duplicate chain ids, non-http RPCs, bad bridge addresses, and **any key field**.

## Usage

```bash
node relayer/selftest.mjs                                                       # pure logic
CONFIG=./relayer/config.json node relayer/relayer.mjs --once                    # dry-run one pass
SPINBRIDGE_ATTESTER_PKS=0x..,0x.. node relayer/relayer.mjs --role attester       # sign only
SPINBRIDGE_RELAYER_PK=0x.. node relayer/relayer.mjs --role relayer --live        # submit deliveries
```

Notes: providers use `cacheTimeout: -1` (instamine chains outrun ethers' 250 ms perform cache); the
state file is written atomically; `deliveredSeen`/`delivered` entries stop re-processing.
