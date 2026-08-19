# SpinXERC20Factory — technical notes

`contracts/src/token/SpinXERC20Factory.sol` · MIT · solc 0.8.24 · evm london · ported from SPINTRADE `SpintradeXERC20Factory` and hardened 2026-08-19 (fixes also applied upstream)

This document explains **what the factory does, how address prediction works, why it matters, what
was wrong with the first version, and every design choice in the current one.** Read it before you
deploy a SPINBRIDGE sovereign token on any chain.

---

## 1. What the factory is for

SPINBRIDGE tokens are *sovereign bridged tokens* (xERC20 / EIP-7281): the same token is meant to exist
on every chain — ETH, Polygon, Arbitrum, Optimism, Blast, 0G, Zilliqa, (the SCIEN·TIFIC Core-7 rail + Base/BSC — see `deploy/spinbridge-legs.json`) —
with each bridge holding its own rate-limited mint/burn allowance.

"The same token on every chain" only means something if it is **literally the same address on every
chain**. Then:

* one bridge configuration (`routes[token][chainId] = token`) covers the whole rail,
* one integration (a DEX listing, a wallet token list, an ENS name) covers the whole rail,
* nobody can be phished with a "the token address on chain X is different, trust me" story,
* an integrator can wire a chain **before the token is deployed there** — because the address is
  known in advance.

The factory achieves this with **CREATE2**, and exposes a `computeXERC20Address` view so anyone can
compute the address off-chain or on-chain *before* deploying. That view is the "prediction".

## 2. How the prediction works (EIP-1014)

Ordinary contract creation (`CREATE`) derives the new address from `(sender, sender_nonce)`. Nonces
differ from chain to chain, so the same deployer gets different addresses on different chains.

`CREATE2` instead derives it from **only three things**:

```
address = keccak256( 0xff ‖ deployer_address ‖ salt ‖ keccak256(initcode) )[12:]
```

* `deployer_address` — the contract executing `CREATE2`; here **this factory**.
* `salt` — 32 bytes chosen by the caller.
* `initcode` — the *creation* bytecode of the contract being deployed **plus its ABI-encoded
  constructor arguments**.

Nothing about the chain, the block, the nonce or the transaction sender enters the formula. So if
the three inputs are identical on two chains, the address is identical.

`computeXERC20Address` simply evaluates that formula without deploying:

```solidity
bytes32 initCodeHash = keccak256(abi.encodePacked(
    type(SpinXERC20).creationCode,          // the token's creation bytecode, from THIS factory's build
    abi.encode(name, symbol, address(this))      // the token's constructor args
));
return address(uint160(uint256(keccak256(abi.encodePacked(
    bytes1(0xff), address(this), _tokenSalt(deployer, salt, symbol), initCodeHash
)))));
```

Two consequences that people miss:

1. **The factory itself must be at the same address on every chain**, because `address(this)` is
   both the CREATE2 deployer and a constructor argument of the token. Deploy the factory through a
   keyless deterministic deployer (Nick's factory `0x4e59b44847b379578588920cA78FbF26c0B4956C`, or a
   CREATE3 factory) with a fixed salt.
2. **The prediction is only as good as the initcode being identical.** `type(...).creationCode` is
   baked into the factory at compile time, so the on-chain view is always consistent with *that*
   factory build. If you rebuild the factory with a different compiler version, optimizer setting or
   `evm_version`, you get a different token creation bytecode → a different factory → different token
   addresses. Pin the toolchain (`foundry.toml`) and never redeploy the factory casually.

### 2.1 What goes into the salt — and why

```solidity
fullSalt = keccak256(abi.encodePacked(deployer, salt, symbol));
```

* `salt` — the caller's free choice (e.g. `keccak256("spintrade.usds.v1")`).
* `symbol` — namespaces the salt so two tokens with different symbols and the same caller-salt cannot
  collide by accident.
* `deployer` (`msg.sender` of `deployXERC20`) — **the security fix.** See §4.1.

### 2.2 What goes into the initcode — and what does not

| in the initcode (affects the address) | NOT in the initcode (does not affect the address) |
|---|---|
| token creation bytecode (compiler-fixed) | `owner` |
| `name` | seeded bridges / limits |
| `symbol` | the chain, block, tx sender |
| `address(this)` (factory) | the lockbox |

That table is the whole reason the salt must be bound to the deployer: **owner is not in the
address**. Anyone who can call `deployXERC20` with our `(salt, symbol, name)` on a chain we have not
reached yet gets *our* address with *their* owner. With the deployer in the salt, only our deployer key
can produce our address.

### 2.3 Worked example

Given: factory at `0x1586…d5d4` on chains A and B, deployer `0xf39F…2266`, salt
`keccak256("spinbridge.e2e.v1.token")`, name `SPIN xSCI`, symbol `xSCI`.

```
computeXERC20Address(0xf39F…2266, "SPIN xSCI", "xSCI", salt) = 0xeB32…6b6E   (chain A)
computeXERC20Address(0xf39F…2266, "SPIN xSCI", "xSCI", salt) = 0xeB32…6b6E   (chain B)   ← identical
computeXERC20Address(0xBAD…,      "SPIN xSCI", "xSCI", salt) = 0x…different  ← squatter cannot claim it
computeXERC20Address(0xf39F…2266, "Spin xSCI", "xSCI", salt) = 0x…different  ← name is in the initcode
```

The same computation is reproducible off-chain (ethers `getCreate2Address`, forge-std
`computeCreate2Address`) — this repository's `deploy/deploy-multichain.mjs` does exactly this
and was cross-checked byte-for-byte against the on-chain view.

## 3. Lifecycle of a token deployed by the factory

```
deployXERC20(name, symbol, salt, owner, bridges[], mint[], burn[])
  1. checks: parallel arrays; owner != 0 and != factory
  2. new SpinXERC20{salt: fullSalt}(name, symbol, address(this))   ← factory is INITIAL owner
  3. for each bridge: token.setLimits(bridge, mint, burn)                ← seeded atomically, as owner
  4. token.transferOwnership(owner)                                      ← factory keeps ONLY setLockbox
  5. emit XERC20Deployed(token, symbol, salt, deployer)

deployLockbox(token, baseToken, salt)          — token OWNER only
  1. new SpinXERC20Lockbox{salt: keccak256(salt, token, baseToken)}(token, baseToken)
  2. token.setLockbox(lockbox)                  ← factory-only in the token, and ONCE
  3. emit LockboxDeployed(lockbox, token, baseToken)
```

Why the factory is the token's *initial* owner: so limits can be seeded in the same transaction as
deployment (no window where the token exists with no policy), then ownership moves to the real owner.
The token's `FACTORY` immutable keeps exactly one residual power for the factory — `setLockbox` — and
the factory only exercises it on the owner's instruction (`deployLockbox` is owner-gated).

Why the lockbox goes through the factory at all: the lockbox must be registered *in the token* to get
its unlimited mint/burn, and the token only trusts its `FACTORY` for that. Routing lockbox deployment
through the factory keeps the trust surface to one immutable address while still letting the lockbox
address be predicted (`computeLockboxAddress`).

## 4. Audit (2026-08-19) — findings in the original version and the fixes

| # | severity | finding | fix |
|---|---|---|---|
| 4.1 | **High** | **Address squatting.** Salt was `keccak256(salt, symbol)`; `owner` is not in the initcode. Anyone could front-run/pre-deploy our exact token address on any chain we had not reached, with themselves as owner (and thus full control of bridge limits, i.e. mint policy) — permanently, since the address can only be created once. | Salt is now `keccak256(msg.sender, salt, symbol)`; `computeXERC20Address(deployer, …)` takes the deployer. Test `testSaltIsBoundToDeployer_noAddressSquatting`. |
| 4.2 | **Critical** | **Lockbox hijack.** `deployLockbox` was permissionless and `setLockbox` re-settable. Anyone could deploy a lockbox over a worthless base token and register it, then mint the xERC20 without limit (Qubit class), or re-point a legitimate lockbox. | `deployLockbox` requires `msg.sender == token.owner()`; `SpinXERC20.setLockbox` reverts `IXERC20_LockboxAlreadySet` if already set. Tests `testOnlyTokenOwnerCanDeployLockbox`, `testLockboxCanOnlyBeSetOnce`. |
| 4.3 | Medium | **Frozen policy footgun.** `owner == address(this)` was accepted ("if owner != this transferOwnership"), leaving the factory as owner forever; the factory has no `setLimits` path, so no bridge could ever be authorised. `owner == 0` reverted only inside OZ. | `InvalidOwner` for zero and factory. Test `testInvalidOwnerRejected`. |
| 4.4 | Low | No way to predict the lockbox address; integrators could not wire it ahead. | `computeLockboxAddress`. Test `testLockboxPredictionMatches`. |
| 4.5 | Low | `XERC20Deployed` did not record who deployed (relevant now that the deployer is part of the address). | event carries `deployer` (indexed). |
| 4.6 | Info | Dead errors `DeployFailed`, `LimitsTooLong`. | removed. |
| 4.7 | Info | Comment "salt is namespaced by symbol so … cannot collide" was true but hid that `name` is also address-relevant. | documented (§2.2, test `testDifferentNameSameSymbolIsADifferentAddress`). |

Not findings, but confirmed: no reentrancy surface (no external calls before state; the only calls
are to contracts this factory just created), no funds held, no upgradeability, no owner of the factory
itself (there is nothing to administer).

## 5. Choices, and the alternatives rejected

| choice | alternative | why this one |
|---|---|---|
| CREATE2 via this factory | CREATE3 (address independent of initcode) | CREATE3 would let name/symbol change without changing the address — but then the *address no longer commits to what the token is*, which is precisely what integrators rely on. Deploy the **factory** via CREATE3/Nick if you want ctor-independence at the factory level; keep tokens CREATE2. |
| salt bound to `msg.sender` | salt bound to `owner` | The owner is a policy address that may legitimately differ per chain or change over time (2-step handoff); the deployer key is the one operational constant across the rail. |
| factory as initial owner, then transfer | pass `owner` straight to the constructor | would put `owner` in the initcode (address changes when the owner changes) *and* forbid atomic limit seeding. |
| lockbox set once | owner-changeable lockbox | the lockbox has an unlimited mint; being able to re-point it is the single most valuable key in the system. If a lockbox must be replaced, deploy a new token address (that is a feature: the address commits to the collateral). |
| owner-only `deployLockbox` | permissionless with base-token allowlist | an allowlist is another admin surface; the token owner already exists and is the natural authority over what backs their token. |
| reject `owner == factory` | allow (original) | there is no path for the factory to ever call `setLimits`; a token owned by its factory has a permanently empty bridge policy. |

## 6. Operating notes

* **Pin the toolchain.** solc `0.8.24`, optimizer 200, and a fixed `evm_version` — this rail
  uses `london` so one artifact serves every chain including Zilliqa (no PUSH0). Different settings ⇒
  different creation bytecode ⇒ different addresses.
* **Deploy the factory deterministically first**, with the same salt, on every chain. Then the token.
* **Same deployer key on every chain** (it is in the salt). Rotate the key ⇒ new address family.
* **Predict, then verify.** Call `computeXERC20Address` (or the off-chain equivalent), deploy, and
  revert your deployment script if the returned address differs (drift guard).
* `name` and `symbol` are immutable inputs to the address. Decide them once.

## 7. Tests

`contracts/test/SpinXERC20.t.sol` — 19 tests: prediction matches deployment (token and lockbox),
CREATE2 collision on re-deploy, deployer-bound salt (no squatting), per-bridge mint/burn limits and
linear refill, burn allowance, owner-only limits, limits ceiling, lockbox wraps/bypasses limits and
releases collateral, factory-only + owner-only + set-once lockbox, invalid owner rejected, name affects
address, ownership lands on the intended owner.
