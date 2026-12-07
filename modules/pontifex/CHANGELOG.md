# Changelog

## [1.1.1] - 2026-12-07

Pontifex became `modules/pontifex` of SPINBRIDGE. One contract changed: `Pontifex.sol`.

### Fixed
- **B1 (HIGH): anyone could attach a Custodia to anyone's Pons.** `consecrareCustodiam` had no caller check. A
  Custodia mints without a limit and a Pons takes exactly one, so a stranger could attach a Custodia over a
  token of their own and mint any supply; the deploy script left the gap open between two transactions.
  Now only the Pons owner may call it (`Pontifex_NotPonsOwner`). Reproduced on v1.1.0 before the fix.
- **B2 (MED): a Custodia over a token with other decimals.** The lockbox is 1:1 in base units and a Pons has 18
  decimals, so a 6-decimal underlying (the deploy script's default, USDC) would misstate every balance by
  10^12. The factory now refuses it (`Pontifex_DecimalsMismatch`), and refuses an underlying with no code
  (`Pontifex_NoUnderlying`). **A Pons still cannot wrap USDC**: that needs decimals chosen at consecration.

### Changed
- `DeployPontifex.s.sol` reads no private key from the environment. The issuer signs from a wallet forge is
  given (`--ledger`, `--account`), with `--sender $ISSUER_ADDRESS`. `UNDERLYING_TOKEN` is required (no USDC
  default); `PONS_NAME` / `PONS_SYMBOL` name the token.
- `scripts/link-libs.sh` fetches the libraries at pinned tags.

### Added
- `test/CustodiaAccess.t.sol`: 6 tests (27 in all).

### Not done
- Slither reports 8 High/Medium results on `src/`, **not triaged**: arbitrary-send-eth (Custodia, Omnipons,
  Aerarium), encode-packed-collision (the Pons salt), incorrect-equality (Aerarium), locked-ether,
  uninitialized-local (PontemWAR). Not audited.

## [1.1.0] - 2026-04-21

### Added
- **PontemWAR.sol** — wARbridge adapter: EIP-712 k-of-n threshold
  attestation, schemeByte dispatch (0x01=ECDSA; PQ bytes reserved for
  EIP-8141 readiness), IDrawbridgeGate admission seam, strict
  ascending-signer dedup, replay protection. Registered SigillumTier 2.
- **Aerarium.sol** — treasury closing the toll loop: receives Troll
  portoria, permissionless distribuere() splits 70/30 (configurable bps)
  between custodiaFund (maintenance) and praemiaFund (validator rewards
  / DAIO treasury).
- **Troll.flatMinimum** — anti-manipulation floor. A user appending a
  non-zero least-significant digit to dodge the trailing-zeros formula
  now pays at least flatMinimum (still capped at baseCost).
- **IPontem.sol** — extracted shared adapter interface.
- **test/PontemWAR.t.sol** — threshold, replay, gate, scheme tests.
- **docs/WARBRIDGE.md** — wARbridge integration summary.

### Changed
- **Ownable2Step everywhere** — Pons (upgradeable variant), Troll,
  Omnipons, Aerarium. Prevents ownership loss via wrong-address transfer.
  Pontifex uses directTransferOwnership (pontifex-gated) for the one-shot
  consecration handoff; all subsequent transfers are two-step.
- PontemAgglayer inbound check order fixed: zero-counterpart checked
  before origin equality (prevents address(0)==address(0) bypass class).

### Audit (v1.0.0 -> v1.1.0)
- A1 (MED): single-step ownership transfer -> Ownable2Step. FIXED.
- A2 (MED): trailing-zeros toll dodging -> flatMinimum floor. FIXED.
- A3 (LOW): tolls accumulated with no disbursement path -> Aerarium. FIXED.
- A4 (LOW): PontemAgglayer checked originAddress before null-counterpart;
  a zero originAddress with unset counterpart would pass the equality
  check. Reordered. FIXED.
- A5 (INFO): no wARbridge integration path -> PontemWAR at tier 2. ADDED.

## [1.0.0] - 2026-04-16
- Exact toll math via TransitOrder.bridgeFee (was approximate).
- PontemAgglayer forwards msg.value (was rejecting).
- Toll capped at baseCost (leading-1 edge case).
- maxCustomRate settable, ABSOLUTE_MAX_RATE=30% ceiling.
- Custodia tests include pons.approve step.
- solc 0.8.26 / cancun for OZ v5.6.1.

## [0.0.1] - 2026-04-14
- Initial release: Pons, Custodia, Pontifex, PontemAgglayer, Omnipons,
  Troll, LimenLibrary, Latin naming.
