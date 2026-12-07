# SPINBRIDGE

[![ci](https://github.com/AgenticPlace/SPINBRIDGE/actions/workflows/ci.yml/badge.svg)](https://github.com/AgenticPlace/SPINBRIDGE/actions/workflows/ci.yml)

**A clean-room, MIT-licensed EVM↔EVM bridge: M-of-N attester settlement over an xERC20 (ERC-7281)
token layer, deployed at the same address on every chain.**

```
send()  burn xSCI on A  ──Sent(opId, Message)──▶  ≥M of N attesters sign (EIP-712, B's domain, B's epoch)
                                                        │
deliver(Message, sigs) on B: peer ✓ route ✓ replay ✓ quorum ✓ ──▶ mint xSCI (within THIS bridge's daily limit)
```

* **Settlement = validator set.** `SpinBridge.deliver` verifies ≥ `threshold` attester signatures on-chain
  (strictly-ascending unique signers, OZ ECDSA, domain bound to the destination chain + bridge + attester
  epoch). Delivery is permissionless.
* **Token = xERC20.** `SpinXERC20` grants *each* bridge its own linear-refilling daily mint and burn limit
  — the issuer, not the bridge, decides the blast radius. `SpinXERC20Lockbox` wraps a canonical asset
  (SCIEN·TIFIC) 1:1 on its home chain; `SpinBridge.sendCanonical` locks + burns in one transaction.
* **Same address everywhere.** One `london` artifact, CREATE2 through `0x4e59…956C`; factory, token and
  bridge land at identical addresses on all 9 rail chains (incl. Zilliqa 32769). Proven on two anvils.
* **No upgrade path, no arbitrary calls, no standing approvals, no zero-default trust.** Attester
  rotation bumps an epoch that voids outstanding signatures without orphaning undelivered messages.

Status: **finished locally, never deployed.** `bash scripts/release-gate.sh` is green, 11/11 (`docs/GATE-REPORT.md`):
- 52 forge tests (3 fuzz properties × 512 runs);
- Slither: 0 High, 2 Medium triaged;
- 59 relayer self-tests, and 7 anvil tests of deliveries that land;
- SDK: 63 JS + 19 Python;
- the 34-assertion two-chain e2e for both asset families;
- a **testnet rehearsal on forks of Sepolia, Base Sepolia and Arc testnet**: the same addresses on all three, the full
  e2e, and a Sepolia → Arc delivery.

What remains is the owner's: keys, attesters, the testnet deploys (`docs/DEPLOY.md` §Testnets) and a professional
audit. Not audited.

## Layout

```
contracts/          Foundry (solc 0.8.24, evm london, OZ 5.0.2)
  src/SpinBridge.sol                 the gateway (send / sendCanonical / deliver / governance)
  src/SpinBridgeMessage.sol          Message struct, EIP-712 typehash, structHash, opId
  src/token/SpinXERC20*.sol          xERC20 token, factory (CREATE2), lockbox — ported from SPINTRADE, hardened
  test/                              SpinXERC20.t.sol · SpinBridge.t.sol · SpinBridge.fuzz.t.sol
  tests/RESULTS.md                   pasted evidence from the last full run
  script/DeploySpinBridge.s.sol      the ONLY signing path: predict → deploy-if-missing → wire → deployments/<chainId>.json
relayer/            attester + relayer (Node, ethers v6 vendored/npm; dry-run default; keys via env only; pure logic + selftest)
sdk/                client SDK — js/ (SpinBridgeClient: quote / buildSend / send / status / waitDelivered) and python/ (spinbridge-sdk,
                    httpx-only, unsigned; used by SPINTRADE's "bridged route" venue); vectors.json pins selectors/topics for both
scripts/            e2e-anvil.sh + e2e.mjs — two chains, real deploy, real relayer, 30 assertions
deploy/             spinbridge-legs.json (rail status), salts.json, deploy-multichain.mjs (predict/probe only — never signs)
docs/               ARCHITECTURE · SECURITY · DEPLOY · RELAYER · INTEGRATION (SPINBRIDGE ⟂ SPINTRADE ⟂ wARbridge boundary) · TECH_MAP · REFERENCE_SET
.github/workflows/  ci.yml — forge (london + gascheck) · relayer + JS SDK selftests (node 20/22) · Python SDK · two-anvil e2e for both asset families
```

## Tokens through Create3d

A second way to deploy a token family: `contracts/script/DeployToken.s.sol` through the included Create3d
factory, so the token's address depends on the deployer, the salt tag, the symbol and the decimals, and not
on the build, the name or the owner. `node deploy/token-deploy.mjs` predicts and checks it without signing.
It needs PUSH0, so it does not replace the `london` CREATE2 path. See [`docs/TOKEN_DEPLOY.md`](docs/TOKEN_DEPLOY.md).

## Quickstart

```bash
cd contracts && bash scripts/link-libs.sh && forge test        # 48/48
node ../relayer/selftest.mjs                                    # 40/40
bash ../scripts/e2e-anvil.sh                                    # 30/30 on two anvils (needs anvil, forge, node)
node ../deploy/deploy-multichain.mjs --offline                  # predicted rail addresses
```

## Design decisions (short)

| decision | why |
|---|---|
| validator set, not intent/relayer or aggregation | it is the trust model already audited for the SPINTRADE lockbox rail (multisig-timelock oracle), it is buildable clean-room, and Across (BUSL) / Chainflip (own chain) were not viable bases |
| xERC20 token layer | per-bridge daily limits bound the loss from any bridge failure and keep the issuer sovereign; SCIEN·TIFIC is fixed-supply so a lockbox is required anyway |
| epoch in the digest, not the opId | rotation kills stale signatures but never strands a message |
| `london` for the whole rail | one initcode hash ⇒ one address, and Zilliqa EVM needs it |
| no bridge fee; the amount arrives whole | BANKON's one fee is PHI, paid in native coin and charged by SPINTRADE's route (`~/SPINTRADE/core/docs/PHI.md`). The bridge has no fee code, so nobody can set a fee on it |
| `payloadHash` in the signed message | binds an arrival order (SPINTRADE `SpinArrival` swap) to the transfer. The bridge only carries the hash and still never calls targets |
| guardian pause-only | fast stop without a fast restart key |
| token `decimals` set at deploy (12 for xwAR) | the lockbox mints base units 1:1, so the xERC20 must mirror its canonical's decimals or every wallet misdisplays by 10^6 |
| SPINTRADE/wARbridge stay outside | see `docs/INTEGRATION.md`: SPINBRIDGE is transport; CEX/AR/custody live elsewhere and call the SDK |

## Licence

MIT. No BUSL/GPL/LGPL code is included; the reference inventory in `docs/REFERENCE_SET.md` was read,
not copied. The xERC20 port is in-house SPINTRADE code (MIT).
