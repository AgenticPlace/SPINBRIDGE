# SPINBRIDGE — deploying tokens through Create3d

The token deployment system: one command per chain puts a SPINBRIDGE token (an xERC20 with per-bridge
limits, and a lockbox on its canonical chain) at **the same address on every chain**, and a second tool
says, before and after, where that address is and whether what sits there is the token you mean.

It is a second path beside the CREATE2 one in [DEPLOY.md](DEPLOY.md). Nothing in the CREATE2 path changed.

> **Status.** Proven on two local anvil chains and on a local fork of Base Sepolia (against the real
> Create3d). This repository has still never signed a public-network transaction.

## Why a second path

| | CREATE2 path (`SpinXERC20Factory`) | Create3d path (`SpinXERC20Create3dFactory`) |
|---|---|---|
| the token's address depends on | the factory, the deployer, the salt, the symbol, **and every byte of the creation code**: compiler build, name, decimals | Create3d, the deployer, the salt tag, the symbol, the decimals |
| one address on every chain needs | one `london` artifact, never rebuilt | the same key and the same four inputs |
| predicting an address needs | the built artifacts | nothing: it is arithmetic (`deploy/create3d-logic.mjs`) |
| limits for a token the deployer will not own | a to-do for the owner | seeded in the deploying transaction |
| lockbox over an asset with other decimals | accepted | refused on chain |
| runs on a `london`-only EVM (Zilliqa 32769) | yes | **no**: Create3d uses PUSH0 |

So the two are not interchangeable: a chain without PUSH0, or without Create3d, stays on the CREATE2 path.

## The parts

```
contracts/create3d/Create3d.sol                 Create3d's source, included to read (not compiled here)
contracts/artifacts/create3d/Create3d.json      its published creation code: the only thing ever deployed
contracts/src/interfaces/ICreate3d.sol
contracts/src/token/SpinXERC20Create3dFactory.sol   deploys tokens and lockboxes through Create3d
contracts/script/DeployToken.s.sol              the signing path, one chain per run
contracts/test-create3d/                        14 tests against the published Create3d bytecode
deploy/create3d-logic.mjs                       pure address math
deploy/token-deploy.mjs                         predict / status / plan — never signs
deploy/token-vanity.mjs                         search for a salt that gives a chosen address prefix/suffix
deploy/token-selftest.mjs                       20 checks on pinned vectors, no RPC
scripts/e2e-token-anvil.sh                      two anvils, 32 assertions
```

## How the address is fixed

```
Create3d.addressOf(d, s) = CREATE( CREATE2(Create3d, keccak256(d ++ s), proxyInitcodeHash), nonce 1 )

salt(x)  = keccak256(abi.encodePacked(SALT_TAG, x))
factory  = Create3d.addressOf(deployer, salt(".create3d-factory"))
token    = Create3d.addressOf(factory, keccak256(abi.encode(TOKEN_TAG, deployer, salt(".token"), keccak256(symbol), decimals)))
lockbox  = Create3d.addressOf(factory, keccak256(abi.encode(LOCKBOX_TAG, salt(".lockbox"), token, canonical)))
```

**In the address, on purpose**

- the deployer: nobody else can take the address on a chain you have not reached;
- the symbol and the decimals: SpinBridge mints on the destination the amount burned on the source, unit
  for unit. One address must never be an 18-decimal token on one chain and a 12-decimal one on another,
  so other decimals are another address.

**Not in the address**: the name, the owner, the limits, the bridge, the compiler build.

**Not in the address, and it matters**: the token's code. Create3d does not check what it deploys. Two
chains hold the same token only if the token factory is the same build on both. `token-deploy.mjs`
compares the factory's code hash across chains and against the local build, and reads the symbol,
decimals and factory back from every token; a difference is reported as `mismatch` and exits 1.

## Build profile

The canonical Create3d bytecode uses PUSH0. The default profile is `london`, whose EVM does not have it,
so anything that calls Create3d runs under the `create3d` profile (`shanghai`, with its own
`out-create3d/` and `cache-create3d/` so the `london` artifacts in `out/` are never overwritten):

```bash
cd contracts
FOUNDRY_PROFILE=create3d forge test                                   # 14 tests
FOUNDRY_PROFILE=create3d forge script script/DeployToken.s.sol ...    # see below
node ../deploy/token-selftest.mjs                                     # 20 checks
bash ../scripts/e2e-token-anvil.sh                                    # 32 assertions on two anvils
```

Run under the default profile, `DeployToken.s.sol` stops in simulation with `NotActivated`.

## Deploying a family

1. **Where will it be?** No build needed.

   ```bash
   node deploy/token-deploy.mjs --offline --asset xwar          # addresses
   node deploy/token-deploy.mjs --asset xwar                    # and each leg's state
   node deploy/token-deploy.mjs --legs deploy/spinbridge-testnet-legs.json --plan --key-env DEPLOYER_PK
   ```

   A leg reported `no_create3d` cannot take this path until the canonical factory is placed there, which
   is its own decision: `DeployToken.s.sol` places Create3d only on local chains 31337 and 31338.

2. **Deploy**, once per chain, from `contracts/`, with the same key every time:

   | var | meaning | default |
   |---|---|---|
   | `SALT_TAG` | salt namespace (in the address) | `spinbridge.v1` |
   | `TOKEN_SYMBOL` / `TOKEN_DECIMALS` | in the address; decimals = the canonical asset's | required |
   | `TOKEN_NAME` | not in the address | required |
   | `OWNER` | token owner | broadcaster |
   | `BRIDGE` | the SpinBridge that gets limits and routes | none |
   | `MINT_LIMIT` / `BURN_LIMIT` | `BRIDGE`'s per-day limits, base units | required with `BRIDGE` |
   | `PEER_CHAIN_IDS` | chains to route the token to | none |
   | `CANONICAL` | `none` · `0x…` · `deploy-mock` · `deploy-mock-war` | `none` |
   | `TOKEN_SALT` | a mined salt (see *A chosen address*); in the address | `salt(".token")` |
   | `CREATE3D` | the Create3d factory on this chain | canonical |

   The script skips whatever is already there, reads back any token it finds at the address before
   trusting it, prints what only the token owner or the bridge owner may do, and writes
   `contracts/deployments/<chainId>.<symbol>.json`.

3. **Check**: `node deploy/token-deploy.mjs --asset <family>` → every leg `live`, no notes.

## A chosen address

Because the address does not depend on the token's code, a salt can be searched for with arithmetic alone,
before anything is built, and it stays good across rebuilds:

```bash
node deploy/token-vanity.mjs --asset xsci --prefix 9999     # → TOKEN_SALT 0x…  and the address it gives
```

Pass that `TOKEN_SALT` to `DeployToken.s.sol` and to `token-deploy.mjs`, the same on every chain. It replaces
`salt(".token")` in the formula above. A mined salt is good for **one** deployer, salt tag, symbol and
decimals: change any of them and the address is another. The search runs at about 2,000 tries a second on a
laptop, and each hex digit multiplies the work by 16: four digits take under a minute, six take hours.

## What is tested

| statement | where |
|---|---|
| the included artifact is the canonical Create3d (address through `0x4e59…956C`, runtime hash) | `test_Artifact_isTheCanonicalCreate3d`, selftest |
| the factory refuses anything that is not Create3d | `test_Constructor_refusesAnythingThatIsNotCreate3d` |
| on-chain and off-chain predictions agree, on pinned vectors | `test_PinnedVectors_matchTheOffChainPredictor`, selftest; one vector also read from the live Create3d on Base Sepolia (2026-12-07) |
| the address does not depend on name, owner or limits | `test_Address_doesNotDependOnNameOwnerOrLimits`, e2e |
| the address depends on deployer, salt, symbol, decimals | `test_Address_commitsToDeployerSaltSymbolAndDecimals` (fails if decimals are dropped from the salt: mutation run 2026-12-07) |
| the predicted address is where the token lands | `testFuzz_ComputeAddress_isWhereTheTokenLands` (512 runs) |
| another deployer cannot occupy the address; a second deploy reverts | `test_AnotherDeployer_cannotOccupyOurAddress`, `test_SecondDeploy_toTheSameAddress_reverts` |
| limits are seeded, then only the owner sets them | `test_Deploy_seedsLimits_thenHandsTheTokenToItsOwner`, e2e |
| lockbox: owner only, once, predicted address, 1:1 | `test_Lockbox_ownerOnly_once_atThePredictedAddress_andOneForOne`, e2e |
| lockbox refuses a missing canonical, other decimals, a token of another factory | `test_Lockbox_refusesAMissingCanonical_andMismatchedDecimals`, `test_Lockbox_refusesATokenOfAnotherFactory` |
| a canonical asset crosses A → B through SpinBridge with tokens of this factory | `test_CanonicalCrossesAToB_throughSpinBridge` |
| one address on two chains with different names and owners; routes and lockbox wired; a second run sends nothing | `scripts/e2e-token-anvil.sh` |
| a mined salt is reproducible, good for one deployer, and the token deploys at the address it promised | selftest, `scripts/e2e-token-anvil.sh` |

## Signing

`token-deploy.mjs` and `token-vanity.mjs` never sign. `DeployToken.s.sol` signs with whatever forge is given:
`--ledger` or `--account <keystore>` on a public network, and `--unlocked --sender <account>` on a local anvil,
where the node signs for its own dev account. No private key is written in this repository, and
`scripts/no-keys.mjs` keeps it so.

## What a deployer must know

- **The key is the address.** Lose the deployer key and the family cannot reach a new chain at its address.
- **The owner can differ per chain** and the tool only notes it. Decide it; do not let it happen.
- **A token deployed through Create3d sees the Create3d proxy as `msg.sender` in its constructor.**
  `SpinXERC20` takes its factory as an argument, so nothing is granted to the proxy.
- **Not audited.** Tests are evidence, not an audit.
