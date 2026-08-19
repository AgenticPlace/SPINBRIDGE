# Open-source bridge implementations — SPINBRIDGE reference set (research note, 2026-07-23)

> Kept for provenance. SPINBRIDGE itself is clean-room MIT and copies code from **none** of these repos;
> the only ported code is the SPINTRADE xERC20 (MIT, in-house). See `../README.md`.

Solidity sources + licences only (build files, tests, artifacts stripped).
Inventory 2026-07-23.

| Repo | Licence | .sol | SOL LOC | Model |
|---|---|---|---|---|
| across-protocol/contracts | BUSL-1.1 | 437 | 64,734 | Intent + relayer fronting, optimistic settlement via UMA |
| lifinance/contracts | LGPL | 541 | 100,788 | Aggregator; Diamond (EIP-2535) + per-bridge facets |
| connext/monorepo | MIT | 427 | 48,926 | Clearing / netting layer |
| synapsecns/synapse-contracts | per-file SPDX | 496 | 72,454 | Canonical tokens + AMM pools, own validator set |
| stargate-protocol/stargate-v2 | BUSL-1.1 | 211 | 29,598 | Unified liquidity over LayerZero messaging |
| SocketDotTech/socket-DL | GPL | 86 | 18,377 | Message-passing data layer, pluggable switchboards |
| hop-protocol/contracts | (unstated) | 79 | 7,690 | Bonder-fronted, AMM per chain |
| debridge-finance/debridge-contracts-v1 | BUSL-1.1 | 47 | 5,029 | Validator set + DLN intent layer |
| chainflip-io/chainflip-eth-contracts | MIT | 62 | 6,828 | Native (non-wrapped) swaps, own validator chain |

## Licence warning — read before copying anything

BUSL-1.1 (Across, Stargate, deBridge) is **not** open source for production use;
it forbids competing commercial deployment until each project's change date.
LGPL (LI.FI) and GPL (Socket) carry copyleft obligations. Only Connext and
Chainflip are MIT and unencumbered for a proprietary SPINBRIDGE.

Hop states no repo-level licence — treat as all-rights-reserved.

## Reading order for an intent-based design
1. across-protocol — SpokePool.sol, then the relayer repayment path
2. chainflip-io — small, MIT, a complete validator-set design end to end
3. connext — netting/clearing, MIT
4. lifinance — only if SPINBRIDGE aggregates rather than settles

## Not included: thirdweb
thirdweb's routing set is not published and is not discoverable from their SDK.
The Bridge module in thirdweb-dev/js is an HTTP client against
api.thirdweb.com/v1/bridge; there is no Solidity anywhere in that repo. Grepping
the full SDK for every major provider name returns zero real references.
