# AgentHolderFeeHook

> **In SPINBRIDGE (2026-12-07):** this folder is the AgenticPlace marketspace `uniswap/hook` project, unchanged, plus `test/BridgedTokenPool.t.sol` (4 tests: the recognised holding is an ERC-20 the bridge would mint). 70 tests in four files. Paths below such as `contracts/inft4/…`, `test/run/hook-fork.sh` and `logs/…` are in that repository, not this one. See [`../README.md`](../README.md).

> **Update 2026-12-06: the hook is live on Unichain Sepolia (chain 1301)**, deployed by agent-8004 against Uniswap's own PoolManager `0x00B036B58a818B1BC34d502D3fE730Db729e62AC`. Hook [`0x233A6D2917b136143eFfC3124A0417fC1c805080`](https://unichain-sepolia.blockscout.com/address/0x233A6D2917b136143eFfC3124A0417fC1c805080), router [`0x3baB97Cf0FdF447cD952e14F57B502F189edC221`](https://unichain-sepolia.blockscout.com/address/0x3baB97Cf0FdF447cD952e14F57B502F189edC221), pool id `0x94d441ea421abeb42c024f49256eecd10e67d478e6b1b93a7d00ec2fa419bb0e`. Two real swaps by the same wallet show the rule: [0.1618% without an agent pass](https://unichain-sepolia.blockscout.com/tx/0x79e8a0519a073fe197818aca7828d1cdb3dd2d527f1fd09c18a94d96bbe30118) and [0.0618% with one](https://unichain-sepolia.blockscout.com/tx/0xcec3f603d237d91ec65b60a162d77d09f3cfe02a536338173235ba969ccb0331). The holder token there is `AgentPass` [`0xA39c827a67724E1995a05dBdc1C3957993795a1C`](https://unichain-sepolia.blockscout.com/address/0xA39c827a67724E1995a05dBdc1C3957993795a1C), a testnet stand-in for iNFT_7857 (which is on Hedera testnet only) that anyone may mint once; the pool's two tokens are test tokens anyone can mint. Not audited. Record: [`uniswap/hook/deployments/1301.json`](deployments/1301.json); log `test/logs/2026-12-06/hook-unichain-sepolia-live.log`; try it at <https://agenticplace.pythai.net/marketspace/uniswap.html>. Statements below that say "not deployed" describe the state before this.

A Uniswap v4 hook that charges a lower swap fee to AgenticPlace agents and their holders. It is built on OpenZeppelin's `BaseHook` through `BaseOverrideFee`. The pool it guards is a market for agents and holders on the hook's chain. It is not where this project's own agent swaps its treasury: that happens on SaucerSwap V2 on Hedera, where the agent's money is.

> Status (2026-12-05): **66 tests pass** in three files, including three 256-run fuzz tests (see "Tested" at the end). The deploy, pool and swap path has been **rehearsed on forks** of Sepolia and Unichain Sepolia against the official PoolManager (2026-12-03). **Not deployed on any chain.** Deployment waits on the operator's choice of chain and on a holder token existing there.

## What it does

| Swapper (after resolution) | Fee |
|---|---|
| Holds an iNFT_7857 (`balanceOf > 0`) | `holderFee` |
| Holds a THOT (`balanceOf > 0`, if a THOT address is configured) | `holderFee` |
| Is the canonical ERC-6551 account of an iNFT or THOT token (the agent treasury) | `holderFee` |
| Anyone else, including address(0) | `baseFee` |

Proposed defaults: `baseFee = 1618` (0.1618%) and `holderFee = 618` (0.0618%), the φ and 1/φ values from the pre-event `GoldenRatioFeeHook` draft (its lines 98 and 161). Both are constructor arguments.

## Where to look

| What | File and lines |
|---|---|
| Contract, inherits `BaseOverrideFee` → `BaseHook` | [`src/AgentHolderFeeHook.sol:48`](src/AgentHolderFeeHook.sol#L48) |
| Immutable config and its checks (no owner, no setters) | [`src/AgentHolderFeeHook.sol:57-119`](src/AgentHolderFeeHook.sol#L57-L119) |
| `getHookPermissions`: afterInitialize + beforeSwap | [`src/AgentHolderFeeHook.sol:125-142`](src/AgentHolderFeeHook.sol#L125-L142) |
| Fee choice (`_getFee`) | [`src/AgentHolderFeeHook.sol:148-155`](src/AgentHolderFeeHook.sol#L148-L155) |
| Fee returned with `OVERRIDE_FEE_FLAG` (inherited) | OpenZeppelin `src/fee/BaseOverrideFee.sol:56-65` |
| Non-dynamic-fee pools rejected (inherited) | OpenZeppelin `src/fee/BaseOverrideFee.sol:35-43` |
| Swapper resolution (trusted router → `msgSender()`) | [`src/AgentHolderFeeHook.sol:165-175`](src/AgentHolderFeeHook.sol#L165-L175), [`:200-215`](src/AgentHolderFeeHook.sol#L200-L215) |
| Holder check (iNFT, THOT, ERC-6551 account) | [`src/AgentHolderFeeHook.sol:177-197`](src/AgentHolderFeeHook.sol#L177-L197), [`:220-252`](src/AgentHolderFeeHook.sol#L220-L252) |
| Router that reports its caller | [`src/HolderSwapRouter.sol:40-99`](src/HolderSwapRouter.sol#L40-L99) |
| Fees through a real v4 `PoolManager` (v4-core `Deployers`): configuration, holders, routers, the ERC-6551 account | [`test/AgentHolderFeeHook.t.sol`](test/AgentHolderFeeHook.t.sol) |
| The lookups at their edges: tokens and routers that revert, burn gas or answer in the wrong shape; unset options; near-miss accounts; wrong address flags | [`test/AgentHolderFeeHookLookups.t.sol`](test/AgentHolderFeeHookLookups.t.sol) |
| The router alone: who pays and receives, what it refuses, reentrancy, what `msgSender()` reports | [`test/HolderSwapRouter.t.sol`](test/HolderSwapRouter.t.sol) |
| Flag mining and deployment | [`script/DeployAgentHolderFeeHook.s.sol`](script/DeployAgentHolderFeeHook.s.sol) |
| Pool creation and a swap that prints the fee | [`script/PoolAndSwap.s.sol`](script/PoolAndSwap.s.sol) |

How v4 applies the fee: the PoolManager reads the hook's third return value only when the pool's fee is `DYNAMIC_FEE_FLAG` (v4-core `src/libraries/Hooks.sol:263`), and `Pool.swap` uses it when the override bit is set (`src/libraries/Pool.sol:303-304`). Those lines are the same in v4-core `bea7f6d` (the mirrored copy) and in `d153b04` (the commit the hook compiles against).

## Who is the swapper?

The `sender` that `beforeSwap` receives is whoever called `PoolManager.swap`. For almost every swap that is a router, not the person. Options considered:

| Option | Trust | Cost | Verdict |
|---|---|---|---|
| Use `sender` as is | None | — | Wrong for every routed swap: the router is judged, not the person. |
| `tx.origin` | None | Cheap | Breaks smart accounts: through an ERC-4337 bundler, `tx.origin` is the bundler. An ERC-6551 treasury is never `tx.origin`. Rejected. |
| Holder signs `hookData` (EIP-712) | None in the router | ECDSA plus a nonce write (~25k gas) on every swap, and a signing round-trip for agents | A signature proves consent, not who pays, so a holder can hand signatures to anyone, which gets the same result as the next option. Without a nonce, signatures can be replayed. Rejected for now. |
| **Router reports its caller (`IMsgSender.msgSender()`)** | The router must report honestly | One `staticcall` | **Chosen**, but only for routers fixed at deploy. |

The hook resolves the swapper like this:

1. If `sender` is one of up to three `trustedRouter`s fixed in the constructor, the hook asks it `msgSender()` and judges that address. This follows v4-periphery's convention (`src/interfaces/IMsgSender.sol:6`, implemented by `PositionManager.sol:191` and `BaseActionsRouter.sol:58`).
2. Otherwise, `sender` is judged as itself. A contract that unlocks the PoolManager and swaps directly gets the discount if it holds the token. An untrusted router is never asked about its caller, so it cannot claim a holder's identity.

`HolderSwapRouter` is the trusted router we ship. It is about 100 lines and exact-input ERC-20 only. The caller always pays and always receives, and `msgSender()` returns address(0) outside a swap. It refuses a pool whose currency0 is the native coin, a zero amount, a passed deadline, an output below the caller's minimum, and a second swap started from inside the first. If the price limit is reached before the whole input is spent, the caller pays only what the pool took. Tokens that charge a fee on transfer are not supported, because the settle helper it uses (OpenZeppelin `CurrencySettler`) works in nominal amounts.

A trusted router that does not implement `msgSender()` resolves to address(0), so nobody swapping through it gets the discount (`test_trustedRouterWithoutMsgSender_resolvesToNobody_baseFee`). Universal Router could be added as a second trusted router, but its testnet addresses are not in our mirror and we have not checked them on chain (see Risks).

### The agent treasury (ERC-6551)

An agent's earnings sit in its `iNFTAccount` (`contracts/inft4/src/iNFTAccount.sol`). That account does not hold the iNFT: the iNFT's holder controls the account. So the hook also counts as a holder any address that is the ERC-6551 account of an iNFT or THOT token on this chain. To check, it reads the salt, chainId, token contract and tokenId from the account's own 128-byte code footer, then recomputes the registry's CREATE2 address using the trusted `accountImplementation` (`src/AgentHolderFeeHook.sol:220-252`). The two addresses match only if the registry deployed exactly that proxy for that implementation. A copy of an account's code at another address, an account from a different registry, a different implementation, an account made for another chain id, and a token from another collection all fail the check (each has a test in `test/AgentHolderFeeHookLookups.t.sol` or `test/AgentHolderFeeHook.t.sol`). The check proves which token an account is bound to. It does not ask whether that token has been minted: the account of a token nobody holds counts as a holder, but it has no holder to act for it, so nobody can swap from it. The layout is the same as `contracts/inft4/src/ERC6551Registry.sol:49-68`.

## Hook address flags (HookMiner step)

v4 reads a hook's permissions from the low 14 bits of its address. This hook needs `AFTER_INITIALIZE_FLAG | BEFORE_SWAP_FLAG` = `1<<12 | 1<<7` = `0x1080`, and no other bit set. `BaseHook`'s constructor calls `Hooks.validateHookPermissions` and reverts on any other address.

`script/DeployAgentHolderFeeHook.s.sol` mines a CREATE2 salt with the algorithm of v4-periphery's `HookMiner.find` (`test/shared/HookMiner.sol:22-41` at `c6e4754`), computing the init-code hash once rather than once per iteration. The deployer is forge's CREATE2 proxy `0x4e59b44847b379578588920cA78FbF26c0B4956C`, the address `HookMiner` names for `forge script` (its line 17). On average about 2^14 = 16,384 tries are needed. The constructor arguments are part of the init code, so **any change to the config means mining again**.

In tests the hook is placed with `vm.etch` at `0x1080 ^ (0x4444 << 144)`, the same way as forge-std's `deployCodeTo`. That function is inlined in the test so constructor reverts can be checked by selector.

## Deployment plan

### Verified v4 addresses

Source: Uniswap's own broadcast logs in `Uniswap/v4-periphery` (`broadcast/<script>/<chainId>/run-latest.json`, mirrored at `~/ethglobal-refs/src/Uniswap_v4-periphery`, periphery commit `645fbc2e`, December 2024). The docs index points to the live page https://developers.uniswap.org/docs/protocols/v4/deployments (`docs/docs.uniswap.org/llms.txt:212`, `llms-full.txt:116-118`), but that page is not in the mirror. Each address below was checked read-only on 2026-12-02:

| Chain (id) | PoolManager | PositionManager | PoolSwapTest | PoolModifyLiquidityTest | StateView |
|---|---|---|---|---|---|
| Sepolia (11155111) | `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543` | `0x429ba70129df741B2Ca2a85BC3A2a3328e5c09b4` | `0x9B6b46e2c869aa39918Db7f52f5557FE577B6eEe` | `0x0C478023803a644c94c4CE1C1e7b9A087e411B0A` | `0xE1Dd9c3fA50EDB962E442f60DfBc432e24537E4C` |
| Base Sepolia (84532) | `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408` | `0x4B2C77d209D3405F41a037Ec6c77F7F5b8e2ca80` | `0x8B5bcC363ddE2614281aD875bad385E0A785D3B9` | `0x37429cD17Cb1454C34E7F50b09725202Fd533039` | `0x571291b572ed32ce6751a2Cb2486EbEe8DEfB9B4` |
| Unichain Sepolia (1301) | `0x00B036B58a818B1BC34d502D3fE730Db729e62AC` | `0xf969Aee60879C54bAAed9F3eD26147Db216Fd664` | `0x9140a78c1A137c7fF1c151EC8231272aF78a99A4` | `0x5fa728C0A5cfd51BEe4B060773f50554c0C8A7AB` | `0xc199F1072a74D4e905ABa1A84d9a45E2546B6222` |

How each was checked (no transactions):

- `cast chain-id` returned the expected id on each RPC: `https://ethereum-sepolia-rpc.publicnode.com`, `https://sepolia.base.org` and `https://sepolia.unichain.org`.
- `cast code <PoolManager>` returned 24,009 bytes on all three chains. Byte-for-byte, the three runtimes differ in exactly 20 bytes. Those 20 bytes are each contract's own address: the `NoDelegateCall` immutable that v4's PoolManager embeds. With each contract's own address masked out, the three bytecodes are identical.
- `cast call <PoolManager> "owner()(address)"` returned `0x5b73C5498c1E3b4dbA84de0F1833c4a029d90519` on all three, the constructor argument in the broadcast logs.
- `PositionManager.poolManager()` and `PoolSwapTest.manager()` each return that chain's PoolManager. PoolModifyLiquidityTest (6,050 bytes) and StateView (3,531 bytes) have code.
- Permit2 `0x000000000022D473030F116dDEE9F6B43aC78BA3` and the CREATE2 proxy `0x4e59…956C` have code on all three chains.

### Rehearsed on forks of Sepolia and Unichain Sepolia (2026-12-03)

`test/run/hook-fork.sh` runs steps 4–6 below end to end on an anvil fork of Sepolia, against the official PoolManager `0xE03A…3543`, with agent-8004 impersonated. No key is loaded, and forge's broadcast files go to a temp directory. Result: **12/12**, log `test/logs/2026-12-03/hook-fork.log`. The same run passes on a fork of Unichain Sepolia with `HOOK_CHAIN=unichain-sepolia` (12/12, `test/logs/2026-12-03/hook-fork-unichain.log`). `hook-fork.sh` accepts only those two chains; Base Sepolia is covered by the dry run in the next section.

| Step | Script | Fork result |
|---|---|---|
| Deploy | `script/DeployAgentHolderFeeHook.s.sol` | router + hook; hook address low bits `0x1080` (AFTER_INITIALIZE \| BEFORE_SWAP) |
| Pool | `script/PoolAndSwap.s.sol:CreatePool` | aUSD/aPAI test tokens, `fee = DYNAMIC_FEE_FLAG`, spacing 60, liquidity through PoolModifyLiquidityTest |
| Swap as non-holder | `script/PoolAndSwap.s.sol:Swap` | PoolManager `Swap` event fee = **1618** pips (0.1618%) |
| Swap as holder | same, after the NFT is minted to the agent | fee = **618** pips (0.0618%) |

On the fork, the "iNFT" is `script/rehearsal/RehearsalNFT.sol`, a stand-in that exists only there, because iNFT_7857 isn't on Sepolia. The real deploy needs a real holder token on the chain (step 2).

### Dry run of the operator scripts on all three chains (2026-12-05)

`script/rehearsal/DryRun.s.sol` runs the three operator scripts, unchanged, one after another in a single `forge script` simulation against the live state of a chain: `DeployAgentHolderFeeHook`, then `CreatePool`, then `Swap` twice (before and after the sender is given the stand-in holder token). It checks the hook's address flags, its PoolManager, its trusted router, and the fee in the official PoolManager's `Swap` event for each swap. It needs no anvil and no key, sends nothing, and refuses to start if forge is given `--broadcast`. `script/rehearsal/dry-run.sh` runs it for each chain:

```sh
script/rehearsal/dry-run.sh                 # sepolia, base-sepolia, unichain-sepolia
script/rehearsal/dry-run.sh base-sepolia    # one chain
```

Result on 2026-12-05, simulated as agent-8004 (`0x8004…C9F0`), log [`logs/2026-12-05-dry-run.log`](logs/2026-12-05-dry-run.log): **3 passed, 0 failed**. This is the first run against Base Sepolia.

| Chain | Block | Hook address in the simulation | Non-holder fee | Holder fee | Gas for all steps |
|---|---|---|---|---|---|
| Sepolia | 12275611 | `0xded6253D93028C30cFE52a2Bd01aA9670EceD080` | 1618 pips | 618 pips | 6,546,613 |
| Base Sepolia | 67737285 | `0x479a1dD0Df98fE149793987F3Fba7C2cF6D5D080` | 1618 pips | 618 pips | 6,458,045 |
| Unichain Sepolia | 69616903 | `0x233A6D2917b136143eFfC3124A0417fC1c805080` | 1618 pips | 618 pips | 6,450,509 |

Every hook address ends in `…080` with low 14 bits `0x1080`. These addresses are not the ones a real deployment will have: the holder token's address is part of the hook's init code, and here it is the stand-in `RehearsalNFT`. The gas figure is forge's estimate for the stand-in, the router, the hook, two test tokens, the pool, the liquidity and two swaps together. The ERC-6551 account path is left unset in this run; it is covered by the unit tests.

### Order of operations (per chain, operator-run)

1. **Choose the chain** (the operator's decision, roadmap 3.2). Unichain Sepolia is Uniswap's own chain; Sepolia is where the ENS names are. Both are funded and rehearsed. The hook's code is the same everywhere.
2. **Deploy or locate iNFT_7857 (and THOT) on that chain.** `contracts/inft4/deployments/` has Hedera testnet (296) and two local chains (1337, 31337). None of them has an official v4 PoolManager, so a holder token must be deployed on the hook's chain first, or a stand-in ERC-721 used and labelled as a stand-in. The hook stores these addresses as immutables, so they must exist before the salt is mined.
3. **For the treasury discount**, deploy or locate the ERC-6551 registry and the `iNFTAccount` implementation on that chain. Otherwise leave both unset (zero).
4. **Dry-run** `INFT=… [THOT=…] [ACCOUNT_REGISTRY=… ACCOUNT_IMPLEMENTATION=…] forge script script/DeployAgentHolderFeeHook.s.sol --rpc-url <rpc>`. The script deploys `HolderSwapRouter`, mines the salt, and deploys the hook through the CREATE2 proxy. Add `--broadcast` only when the operator chooses to.
5. **Create the pool** with `fee = LPFeeLibrary.DYNAMIC_FEE_FLAG` (`0x800000`), `hooks = <hook>`, and a tick spacing such as 60. Add liquidity through PositionManager, or PoolModifyLiquidityTest on a testnet.
6. **A swap from an agent's account.** From the iNFTAccount (holder-signed `execute`, or an ERC-6551 module with permission for exactly `HolderSwapRouter.swapExactIn`), approve the router and call `swapExactIn`. The PoolManager's `Swap` event records the fee charged as its last field.

## Dependencies

The dependencies are not committed: `lib/` is gitignored and about 420 MB. `./fetch-deps.sh` clones OpenZeppelin uniswap-hooks at the pinned commit and initialises the three submodules the hook needs. On this machine they are present, at these commits (read with `git submodule status` on 2026-12-05):

| Path | Repo | Commit | Used for |
|---|---|---|---|
| `lib/uniswap-hooks` | https://github.com/OpenZeppelin/uniswap-hooks | `b5f10574f943911635754dd76ed6ce95858b7d93` (v1.3.0 headers) | `BaseHook`, `BaseOverrideFee`, `CurrencySettler` |
| `lib/uniswap-hooks/lib/v4-core` | https://github.com/Uniswap/v4-core | `d153b048868a60c2403a3ef5b2301bb247884d46` | `PoolManager`, `Hooks`, `LPFeeLibrary`, and the `Deployers` test harness |
| `…/v4-core/lib/solmate` | https://github.com/transmissions11/solmate | v4-core's pin | `MockERC20` in tests and in `CreatePool`; `Owned` for PoolManager |
| `lib/uniswap-hooks/lib/openzeppelin-contracts` | https://github.com/OpenZeppelin/openzeppelin-contracts | `fcbae5394ae8ad52d8e580a3477db99814b9d565` | `SafeERC20` for `CurrencySettler` |
| `lib/uniswap-hooks/lib/forge-std` | https://github.com/foundry-rs/forge-std | `a6d71da563bbb8d6eef8fbec3a16c61c603d2764` | Tests and scripts |
| `lib/uniswap-hooks/lib/v4-periphery` | https://github.com/Uniswap/v4-periphery | `7ebd04b161745b75ed0c24ba2df3bc7c25f65606` | **Not used.** No file here imports periphery: `IMsgSender` is declared in the hook's source and the HookMiner loop is written into the deploy script. `fetch-deps.sh` does not initialise it. |

`remappings.txt` points at these paths. The compiler is solc 0.8.26, which v4-core's `PoolManager.sol` requires exactly (`pragma solidity 0.8.26`).

The source mirror under `~/ethglobal-refs/src` was used for reading only. Its v4-core is at `bea7f6d` and its v4-periphery at `c6e4754`, which are not the commits the hook compiles against; where this README cites a line from the mirror, it says so.

## Risks

- **Holders can share the discount.** A holder can route other people's swaps through a contract that holds an iNFT or THOT, since an untrusted `sender` is judged as itself (`test_untrustedSender_isJudgedAsItself`). The same happens if a holder signs for others under any signature scheme. iNFTs are mostly soulbound (`iNFT_7857.sol:207`, ERC-5192), which limits renting them out. THOT is more open: THOT_v1 transfers freely (`THOT_v1.sol:167-180`), and THOT_v2 blocks a transfer only once a token is bound (`THOT_v2.sol:259-263`). Configuring THOT_v2 narrows this, but the hook does not check `bound`.
- **Flash-borrowed THOT.** If THOT can be transferred and borrowed within one transaction, a non-holder can hold one for the length of a swap. The discount is bounded at `baseFee - holderFee` per swap, and LPs bear the cost. A minimum holding period would need state and a snapshot; out of scope for now.
- **Trusted routers are trusted.** A trusted router that reports a false `msgSender()` grants the discount to anyone (`test_trustedRouterIsBelieved_whateverItReports` shows it). The list is immutable: if a router turns out to be bad, the only fix is a new hook and a new pool (no owner exists to remove it). Universal Router is not on the list: its testnet addresses are not in the mirror and are unverified.
- **Quotes show the base fee.** The v4 Quoter and other simulators call the PoolManager themselves, so the hook judges the quoter and quotes `baseFee`. Agents should compute holder output off chain or use `feeForSwapper`.
- **External calls.** Lookups are `staticcall`s capped at 50k gas that copy at most 32 bytes back. A token or router that reverts gives the base fee rather than reverting the swap. A token that makes `balanceOf` cost more than 50k gas would deny the discount, not block swaps; the swapper then pays for the 50k gas the lookup burned. These cases are tested in `test/AgentHolderFeeHookLookups.t.sol`.
- **Version drift.** The testnet PoolManagers are the December 2024 v4 release. The hook compiles against uniswap-hooks' pinned v4-core `d153b04`. v4's `IHooks` ABI has not changed between them (only Solidity file locations moved). The swap path has run against the official PoolManager's code on forks of Sepolia and Unichain Sepolia (12/12 each), but not yet in a real transaction on either chain.
- **Deploy order.** The hook stores iNFT/THOT, registry, implementation and router addresses as immutables. All must exist, with final addresses, before mining, and any change means a new hook and a new pool.
- **An account bound to a token that does not exist.** `isHolder` is true for the ERC-6551 account of any iNFT or THOT token id, minted or not. Nobody controls the account of an unminted token (`iNFTAccount.owner()` follows `ownerOf`), so there is no one to use the discount; if the token is minted later, its holder controls the account as intended.
- **No fee-on-transfer tokens through `HolderSwapRouter`.** It settles and takes nominal amounts.
- **Experimental base.** OpenZeppelin marks `BaseHook` "experimental software … as is" (`BaseHook.sol:31-34`). Neither this hook nor `HolderSwapRouter` has been audited.

## Tested (2026-12-05)

Run from this folder, one test file at a time (the build machine is small, so sparse mode compiles only what the file needs):

```sh
FOUNDRY_SPARSE_MODE=true forge test --match-path "test/AgentHolderFeeHook.t.sol"
FOUNDRY_SPARSE_MODE=true forge test --match-path "test/HolderSwapRouter.t.sol"
FOUNDRY_SPARSE_MODE=true forge test --match-path "test/AgentHolderFeeHookLookups.t.sol"
```

| File | Result | What it covers |
|---|---|---|
| `test/AgentHolderFeeHook.t.sol` | 24 passed, 0 failed | Permissions and address flags, constructor checks, base and holder fees read from the PoolManager's `Swap` event, trusted and untrusted routers, the ERC-6551 account of an iNFT; one fuzz test |
| `test/HolderSwapRouter.t.sol` | 14 passed, 0 failed | Both swap directions, the caller pays and receives, the router keeps nothing, deadline, zero amount, native-currency pool, minimum output, missing approval, `unlockCallback` caller, a token that reenters during the swap; one fuzz test |
| `test/AgentHolderFeeHookLookups.t.sol` | 28 passed, 0 failed | Holder tokens that revert, have no code, return too little, return too much or burn their gas; routers that lack `msgSender()`, return more than an address, or lie; THOT unset; the account path unset; accounts for a THOT, another salt, another chain, another registry, a copied bytecode, an unminted token; a zero holder fee; wrong address flags; one fuzz test |

**66 passed, 0 failed.** Each fuzz test runs 256 times. The output is in [`logs/2026-12-05-forge-test.log`](logs/2026-12-05-forge-test.log); the first file's earlier run is in `test/logs/2026-12-03/uniswap-hook-tests.log` at the repository root. forge 0.3.0, solc 0.8.26.

Not tested: a deployment or a swap in a real transaction on any chain; the hook together with Universal Router or PositionManager as a trusted router; exact-output swaps (the router has none).
