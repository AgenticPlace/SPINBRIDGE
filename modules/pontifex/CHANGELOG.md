# Changelog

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
