# Security Model — v1.1.1

| Threat | Mitigation | Residual |
|--------|------------|----------|
| Compromised bridge/attestors | Per-bridge Limen daily cap | Issuer must revoke |
| Forged AggLayer message | 3-check verification + pessimistic proof | SP1/Plonky3 soundness |
| Forged wAR crossing | EIP-712 k-of-n + replay guard + gate | k attestor keys stolen (Limen-bounded) |
| Toll dodging (sparse baseCost) | flatMinimum floor | Owner must set nonzero |
| Ownership fat-finger | Ownable2Step everywhere | Pending owner must accept |
| Toll extraction | maxCustomRate<=30% hard ceiling | — |
| A stranger's Custodia on your Pons (v1.1.0) | Only the Pons owner may attach one, over a real 18-decimal token | Owner must choose the genuine asset |
| Quantum ECDSA break | schemeByte dispatch reserves PQ slots | Verifier branch not yet live |

Audit status: NOT independently audited. LimenLibrary math = audited
defi-wonderland/xERC20. Bridge checks = audited BuildOnPolygon pattern.
New in v1.1.0 (PontemWAR, Aerarium, flatMinimum) = unaudited.
v1.1.1 = unaudited. Slither's 8 High/Medium results on src/ are not triaged (CHANGELOG.md).

Disclosure: security@openbdk.org
