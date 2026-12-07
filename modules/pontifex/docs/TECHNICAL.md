# Technical Reference — Pontifex v1.1.0

## Compilation status
All 8 source contracts compile with ZERO errors: solc 0.8.26,
OpenZeppelin v5.6.1, EVM target cancun. Verified via solcjs during build.
Tests require forge-std (forge install).

## Components
| Contract | Purpose | Tier |
|----------|---------|------|
| Pons | xERC20 with per-bridge Limens, Ownable2Step | — |
| Custodia | 1:1 lockbox, immutable, ReentrancyGuard | — |
| Pontifex | CREATE2 factory, deterministic addresses | — |
| PontemAgglayer | AggLayer Unified Bridge adapter | 0 |
| PontemWAR | wARbridge k-of-n EIP-712 adapter | 2 |
| Omnipons | trust-tier router + Troll integration | — |
| Troll | golden-ratio toll, flatMinimum, base cap | — |
| Aerarium | treasury: 70/30 maintenance/rewards | — |

## v1.1.0 audit fixes
- A1 Ownable2Step on Pons/Troll/Omnipons/Aerarium (ownership-loss class)
- A2 Troll.flatMinimum defeats trailing-zeros toll dodging
- A3 Aerarium closes the toll->rewards loop (distribuere() permissionless)
- A4 PontemAgglayer null-counterpart checked BEFORE origin equality
- A5 PontemWAR: wARbridge integration at tier 2

## Toll formula (v1.1.0)
    toll = phi * 10^trailingZeros(baseCost) / 1e18   (or baseCost*customRate/1e18)
    toll = max(toll, flatMinimum)
    toll = min(toll, baseCost)

## PontemWAR security invariants
- EIP-712 domain separation per chain+contract (no cross-replay)
- claimed[digest] replay protection
- Strictly ascending signer order (structural dedup)
- schemeByte 0x01 = ECDSA; unknown bytes revert (PQ slots reserved)
- IDrawbridgeGate.isOpen() gates transire AND adventus
- Total attestor compromise bounded by Pons daily Limen

## Remaining limitations
- No independent security audit (inherited math is audited; new paths not)
- Multi-hop not atomic (one tx per hop, AggLayer settlement between)
- CCTP/LayerZero adapters not implemented (interface ready)
- ValidatorRegistry consensus engine integration external (companion pkg)
- Pons ownership should be multisig+timelock in production
- PontemWAR attestor set is constructor-immutable in v1.1.0; rotation
  requires new adapter deployment + Limen migration (deliberate: mutable
  attestor sets were the Ronin failure mode)

## Ecosystem wiring
- DAIO governs IDrawbridgeGate (WarCouncil/DeadmansSwitch close, Senatus open)
- x402 (Algorand, parsec) gates AR.IO-side services; independent revenue leg
- chainmapping per agenticplace.pythai.net/allchain.html
- telemetry published via mindX to rage.pythai.net
- Foundry testing; mainnet-only deployment (cypherpunk2048)
