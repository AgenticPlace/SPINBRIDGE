# modules/uniswap: the Uniswap work, brought over from the Drawbridge

Two self-contained Foundry projects. Neither is imported by `SpinBridge.sol`, and the bridge knows nothing about
them: a pool sets a price, a hook sets a fee, and the bridge only moves tokens (`docs/INTEGRATION.md`).

| Folder | What | Uniswap | Licence | Tests |
|---|---|---|---|---|
| [`hook/`](hook/README.md) | `AgentHolderFeeHook`: a swap pays `baseFee`; a swap by a recognised holder pays `holderFee`. `HolderSwapRouter`: the router that tells the hook who is swapping. Deploy, pool and swap scripts, and the record of the Unichain Sepolia deployment (chain 1301). | v4 (OpenZeppelin `BaseOverrideFee`) | MIT | 80 |
| [`swappai/`](swappai/) | `swapPAI`: redeem PAI into another coin, or pay for PAI with another coin, in one transaction, beside the PAI CreditWell. The pool sets the price; PAI itself always enters and leaves at exactly 1 USDC. The phi fee (16.18 % of the call's gas fee) goes to the Treasury. | v3 (SwapRouter02) | Apache-2.0 | 13, on a fork |

Source: AgenticPlace marketspace, `uniswap/hook` and `bridge/drawbridge/src/{swap_pai,treasury,base/coin}.sol`, as
they stood on 2026-12-06. The contracts are unchanged; file paths named in their comments (`contracts/inft4/…`,
`uniswap/hook/README.md`) are paths in that repository. One test file is new here: `hook/test/BridgedTokenPool.t.sol`.

## Price setting, and the discount for a recognised holding

- **The fee is the hook's.** The pool is created with `LPFeeLibrary.DYNAMIC_FEE_FLAG`; `beforeSwap` returns the fee
  for that one swap with the override flag. Defaults follow the golden pair: **1618 pips** (0.1618 %) for everyone,
  **618 pips** (0.0618 %) for a holder. Both are constructor arguments and immutable.
- **A holding is `balanceOf(who) > 0`** on one or two tokens fixed at deploy, or being the ERC-6551 account of one
  of their token ids. The hook was written for iNFT_7857 and THOT (ERC-721), and the same call recognises an ERC-20
  balance. So the recognised holding can be a token the bridge mints on that chain: `BridgedTokenPool.t.sol` runs
  that case through a real v4 PoolManager (4 tests).
- **An ERC-20 holding moves freely, and the discount moves with it.** One base unit is a holding. With an ERC-20
  the discount is therefore open to anyone who acquires a unit, for the length of a swap if it can be borrowed.
  The loss per swap is bounded at `baseFee - holderFee`, and the pool's LPs bear it. A soulbound token does not
  have this property; choose the holder token with that in mind (`hook/README.md`, "Risks").
- **The price is the pool's.** Neither contract reads an oracle. `swapPAI` and `HolderSwapRouter` both take the
  caller's minimum output and revert below it.

## HolderFeeHook: the hook as a module other projects can use

`hook/src/HolderFeeHook.sol` is the general form of `AgentHolderFeeHook`, which stays unchanged because it is
deployed. What differs:

- **Named holdings, one to four.** Each is a token, a least balance and its own fee. A swapper pays the lowest fee
  among the holdings it meets. One token listed twice makes a ladder (1 token → 1000 pips, 1,000 tokens → 618).
- **A least balance.** This answers the dust problem above for ERC-20 holdings; a lent balance still counts.
- **A token-bound account** meets a holding only when its least balance is 1 (it stands for the holder of one NFT).

| To use it | File |
|---|---|
| Read a hook from a contract or a router, no Uniswap import | `hook/src/interfaces/IHolderFeeHook.sol` |
| ABIs (`export-abi.sh --check` fails when they are stale) | `hook/export/abi/*.json` |
| Settings as data: the constructor's rules, the deploy file, reading a live hook. No dependency, node or browser | `hook/export/hook-logic.mjs` (39 self-tests) |
| Deploy from a settings file, no key in the environment | `hook/script/DeployHolderFeeHook.s.sol`, `hook/config/example.json` |
| Choose and check settings, read a deployed hook | `hook/ui/admin.html` |

**The settings page.** `cd modules/uniswap/hook && python3 -m http.server 8791 --bind 127.0.0.1`, then open
`http://127.0.0.1:8791/ui/admin.html`. It checks settings as the constructor will, shows what each holding pays,
and writes the deploy file. Its second tab reads a deployed hook's settings and the fee an address would pay. It
signs nothing and holds no key. The hook has no owner, so "settings" are chosen once: a change is a new hook.

In another Foundry project: add this folder as a dependency, map `@openzeppelin/uniswap-hooks/` and
`@uniswap/v4-core/` as `hook/remappings.txt` does, and import `HolderFeeHook.sol`; or import only the interface.

## Run

```sh
cd modules/uniswap/hook && ./fetch-deps.sh          # ~420 MB into lib/ (gitignored)
for f in AgentHolderFeeHook HolderSwapRouter AgentHolderFeeHookLookups BridgedTokenPool HolderFeeHook; do
  FOUNDRY_SPARSE_MODE=true forge test --match-path "test/$f.t.sol"; done
cd ../swappai && BASE_SEPOLIA_RPC=https://sepolia.base.org forge test   # reads Base Sepolia; skipped without the variable
```

`swappai` uses the hook's `lib/` for forge-std and solmate. Its tests fork Base Sepolia, where the CreditWell,
basePAI and Uniswap v3 are deployed; they send nothing.

## Not done

- `HolderFeeHook` is not deployed anywhere; its deploy script has run only as a simulation against Unichain Sepolia.
- No audit of either project. OpenZeppelin marks `BaseHook` experimental.
- The hook is deployed on Unichain Sepolia only, with a stand-in holder token (`hook/deployments/1301.json`).
- No pool exists for a SPINBRIDGE token. `BridgedTokenPool.t.sol` uses a mock ERC-20 in place of a `SpinXERC20`.
- SPINTRADE does not route to these pools yet; that adapter belongs in SPINTRADE.
