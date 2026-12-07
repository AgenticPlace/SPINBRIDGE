# SPINBRIDGE — build, test, deploy

> **This repository has never signed a public-network transaction.** Everything below is proven on two
> local anvil chains. The signing path (`forge script`) is the same one you would use on the rail; the
> Node tool only predicts and probes.

> **Tokens through Create3d** (an address that does not depend on the build, the name or the owner) are a
> second path with its own script, tool and profile: [TOKEN_DEPLOY.md](TOKEN_DEPLOY.md).

## Toolchain

* Foundry (`forge`/`anvil`/`cast`; verified with forge 0.3.0), Node ≥ 20, solc 0.8.24 (forge fetches it).
* `contracts/lib/` is gitignored. `bash contracts/scripts/link-libs.sh` symlinks the pinned local checkouts
  of **OpenZeppelin 5.0.2** and **forge-std 1.15.0**, or `git clone`s the same tags.
  OZ **must** stay ≤ 5.0.x: 5.1+ uses `mcopy`, which does not compile under `london`.
* ethers v6 for the relayer resolves from `$SPINBRIDGE_ETHERS`, the DeltaVerse vendored UMD, or
  `npm i ethers@6` — no CDN.

## One artifact, one address: why `evm_version = "london"`

A CREATE2 address is `keccak256(0xff ‖ deployer ‖ salt ‖ keccak256(initcode))`. A cancun build and a
london build have different initcode, hence different addresses. Zilliqa EVM (32769) does not accept
PUSH0/MCOPY, so the whole rail builds **london** — one artifact, one address on every chain.
`FOUNDRY_PROFILE=gascheck` builds cancun for local gas comparison only; never deploy from it.

## Build & test

```bash
cd contracts && bash scripts/link-libs.sh
forge build && FOUNDRY_PROFILE=gascheck forge build     # both profiles compile
forge test -vv                                          # 48 tests (token 19, bridge 26, fuzz 3)
forge snapshot && forge fmt --check
node ../relayer/selftest.mjs                            # 40 checks, no RPC
bash ../scripts/e2e-anvil.sh                            # two anvils, deploy both, relayer, 30 assertions + SDK live tests
ASSET=xwar bash ../scripts/e2e-anvil.sh                 # the 12-decimal family
node ../sdk/js/selftest.mjs && python3 -m pytest ../sdk/python -q   # SDK unit tests (CI runs all of this)
```

`contracts/tests/RESULTS.md` holds pasted output from the last run.

## Asset families (xSCI, xwAR, …)

One `SALT_TAG` ⇒ one factory and one bridge per chain. A **family** is `{TOKEN_NAME, TOKEN_SYMBOL,
TOKEN_DECIMALS, CANONICAL}`: the factory namespaces the token salt by (deployer, symbol) and the lockbox salt
by (token, canonical). Re-running the script with another symbol adds only the token (+ lockbox on its
canonical chain) and wires routes/limits — factory and bridge are found live. `deploy/spinbridge-legs.json →
assets` lists the families; `node deploy/deploy-multichain.mjs --asset xwar` predicts/probes one.
**`TOKEN_DECIMALS` must equal the canonical's decimals** (the lockbox is 1:1 in base units): 18 for
SCIEN·TIFIC, 12 for wAR. Decimals are part of the initcode ⇒ part of the address.

## Salts

`deploy/salts.json`. All salts are `keccak256(abi.encodePacked(SALT_TAG, suffix))` with suffixes
`.factory .token .bridge .lockbox .mock-canonical`; the token salt is further namespaced by
`(deployer, symbol)` inside the factory. Production tag `spinbridge.v1`; e2e tag `spinbridge.e2e.v1`.
**Never reuse a tag with different constructor inputs** — you would get a different address and a
confusing "drift" revert from the script.

## The deploy script (`contracts/script/DeploySpinBridge.s.sol`)

Env inputs (identical on every chain for identical addresses):

| var | meaning | default |
|---|---|---|
| `SALT_TAG` | salt namespace | `spinbridge.v1` |
| `OWNER` | bridge + token owner (Ownable2Step) | broadcaster |
| `OWNER_IS_EOA` | must be `1` when `OWNER` is another address with **no code on this chain**. Without it the script stops: a mistyped multisig address, or a multisig that exists on another chain only, cannot become the owner | unset |
| `ATTESTERS` | comma list | required |
| `THRESHOLD` | M of N | required |
| `PEER_CHAIN_IDS` | comma list of remote chain ids to wire | none |
| `TOKEN_NAME` / `TOKEN_SYMBOL` / `TOKEN_DECIMALS` | xERC20 (decimals = canonical's) | `SPIN xSCI` / `xSCI` / 18 |
| `MINT_LIMIT` / `BURN_LIMIT` | this bridge's per-day limits on the token | 1000e18 |
| `CANONICAL` | `none` · `deploy-mock` (18-dec fixed-supply mock) · `deploy-mock-war` (12-dec mock) · `0x…` | `none` |
| `MOCK_HOLDER` | who gets the mock's genesis supply | broadcaster |

Per chain: `forge script script/DeploySpinBridge.s.sol --rpc-url <rpc> --ledger --sender <owner> --broadcast`
(or `--account <keystore name>`). A key never goes on a command line. On a local anvil the node signs:
`--unlocked --sender <account> --slow` (`scripts/anvil-accounts.sh`; without `--slow` the burst can reach
anvil out of nonce order and hang). The script predicts each address, deploys only what is missing (idempotent), reverts on
drift, wires `setLimits`/`setPeer`/`setRoute`/`setLockbox` when `OWNER == broadcaster`, and writes
`contracts/deployments/<chainId>.json`.

## Rail

`deploy/spinbridge-legs.json` — the SCIEN·TIFIC Core-7 rail (1, 137, 42161, 10, 81457, 16602, 32769) plus
Base and BSC as expansion. `node deploy/deploy-multichain.mjs` predicts every address from the built
artifacts + env inputs and probes each leg (RPC reachable, CREATE2 deployer present, code at predicted
addresses), writing statuses back. Last probe: all 9 legs reachable, deployer present everywhere,
**all `not-deployed`**. Prediction was cross-checked against the forge script on anvil (identical).

## Testnets (rehearsed; not deployed)

`deploy/spinbridge-testnet-legs.json` holds the testnet rail. Nick's CREATE2 factory is on all four chains:

| leg | role |
|---|---|
| Sepolia 11155111 | canonical, with a mock asset in the lockbox |
| Base Sepolia 84532 | remote |
| Arbitrum Sepolia 421614 | remote |
| Arc testnet 5042002 | remote; Circle's chain, where USDC is the gas coin |

```bash
bash scripts/release-gate.sh                                                       # must be green first
bash scripts/rehearse-testnet.sh                                                   # the launch, on forks of three of them
node deploy/deploy-multichain.mjs --legs deploy/spinbridge-testnet-legs.json --plan [--key-env NAME]
```

**The rehearsal** runs the real `DeploySpinBridge` on forks of Sepolia, Base Sepolia and Arc testnet: the same
factory, token and bridge on all three. It then runs the full e2e (34/34) on Sepolia ↔ Base Sepolia and delivers a
Sepolia → Arc transfer with the real relayer.

**`--plan`** probes each testnet and prints the owner's exact forge command per leg (`--ledger` by default; keys never
in a command), the relayer config and the post-deploy steps. It signs nothing.

**Arc testnet** blocklists `0x70997970C51812dc3A010C7d01b50e0d17dc79C8`, anvil's #1, so it must never be an
operator key there.

## Going live (checklist — none of this has been done)

1. Decide the canonical chain for SCIEN·TIFIC (default Ethereum) and the attester operators (≥ 5,
   threshold ≥ 3), owner multisig, guardian key, per-chain daily limits. (No fee collector: the bridge has no fee.)
2. Run the script on the canonical chain with `CANONICAL=0x99999923fAb5D50Df0F3b2F89a49d18EC82Bea79`,
   then on each remote chain with `CANONICAL=none`, all with the same `PEER_CHAIN_IDS` set (every other
   leg) — or wire peers/routes afterwards as the owner.
3. `node deploy/deploy-multichain.mjs` → every leg `live` at the same addresses.
4. Owner: `transferOwnership(multisig)` on each bridge and token → multisig `acceptOwnership` (2-step).
5. Start ≥ threshold attesters (`relayer.mjs --role attester`) and one or more relayers (`--role relayer
   --live`) with keys in env only, or with addresses only and a signer you run behind the rpc
   ([RELAYER.md](RELAYER.md) §Signing without a key in the process); keep the guardian hot.
6. Verify source on each explorer; record addresses in this file and in `spinbridge-legs.json`.
7. Professional audit before opening limits above trivial amounts.
