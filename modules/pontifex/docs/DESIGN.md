# Design Rationale — v1.1.0

Two-layer thesis: AggLayer (zero-trust) inside its ecosystem; Pons
sovereignty with Limens everywhere else. wARbridge (PontemWAR) is the
worked example: k-of-n trust quarantined at the Arweave edge, tier-2
labeled, Limen-bounded, gate-controlled — then zero-trust AggLayer
transport for everything interior.

The failure mode Pontifex is built against: Ronin lost $624M in ONE
transaction because nothing bounded the withdrawal. Every Pontem here
is bounded by its daily Limen regardless of trust tier. The question is
never "can this bridge fail?" — it is "how much can it lose per day
before revocation?"

Toll economics: golden-ratio positional fee, ~3.5% of gas costs,
flatMinimum floor against manipulation, capped at baseCost. Aerarium
splits 70/30 between maintenance and validator rewards, closing the
economic flywheel: usage -> tolls -> rewards -> more validators ->
more security -> more usage.

Heritage: EIP-7281 (Connext), defi-wonderland/xERC20, BuildOnPolygon/
usdc-lxly, wARbridge (DELTAVERSE), AggLayer (Polygon Labs + Succinct).
