# Security Model — v1.1.0

| Threat | Mitigation | Residual |
|--------|------------|----------|
| Compromised bridge/attestors | Per-bridge Limen daily cap | Issuer must revoke |
| Forged AggLayer message | 3-check verification + pessimistic proof | SP1/Plonky3 soundness |
| Forged wAR crossing | EIP-712 k-of-n + replay guard + gate | k attestor keys stolen (Limen-bounded) |
| Toll dodging (sparse baseCost) | flatMinimum floor | Owner must set nonzero |
| Ownership fat-finger | Ownable2Step everywhere | Pending owner must accept |
| Toll extraction | maxCustomRate<=30% hard ceiling | — |
| Quantum ECDSA break | schemeByte dispatch reserves PQ slots | Verifier branch not yet live |

Audit status: NOT independently audited. LimenLibrary math = audited
defi-wonderland/xERC20. Bridge checks = audited BuildOnPolygon pattern.
New in v1.1.0 (PontemWAR, Aerarium, flatMinimum) = unaudited.

Disclosure: security@openbdk.org
