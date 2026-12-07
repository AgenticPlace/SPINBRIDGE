# wARbridge Integration

How the wARbridge (wrapped-AR threshold-signature bridge) integrates into
Pontifex as a Pontem adapter.

## What wARbridge is

wARbridge is the DELTAVERSE EIP-712 threshold-signature bridge connecting
EVM chains to the Arweave/AR.IO ecosystem. Its four design pillars, all
preserved in the PontemWAR adapter:

1. **EIP-712 typed structured signing.** Every crossing is a typed
   `Crossing(destinationNetwork, destinationAddress, amount, nonce,
   sourceChainId)` struct, domain-separated per chain and per contract.
   No raw message signing; no cross-contract replay.

2. **k-of-n threshold attestation.** A crossing is admitted only when at
   least `threshold` distinct attestors from the configured set have
   signed the EIP-712 digest. Signatures must be submitted in strictly
   ascending signer order, which makes duplicate-signer attacks
   structurally impossible without set lookups.

3. **schemeByte dispatch (PQ-ready, EIP-8141 alignment).** The first byte
   of every signature selects the verification scheme. `0x01` = ECDSA/
   secp256k1 (live today). Future bytes are reserved for post-quantum
   schemes (Falcon, Dilithium). When EIP-8141-era signatures arrive, the
   contract admits them by adding a verifier branch behind the same byte
   switch — no redeployment, no migration, no address change.

4. **IDrawbridgeGate seam.** Admission policy is separated from signature
   verification. The gate contract answers one question — `isOpen()` —
   and governance can raise the drawbridge (halt all crossings) without
   touching, pausing, or upgrading the cryptographic verification path.
   The gate is the openBDK DAIO's control point: WarCouncil or
   DeadmansSwitch can close it; Senatus can reopen it.

## Where it sits in the Sigillum trust hierarchy

PontemWAR is registered at **SigillumTier.XERC20_LIMITED (tier 2)**:

    Tier 0  AGGLAYER            pessimistic proofs (zero-trust)
    Tier 1  CCTP                Circle attestation
    Tier 2  XERC20_LIMITED      <- PontemWAR lives here
    Tier 3  EXTERNAL_VALIDATOR  LayerZero / Wormhole class

k-of-n external attestation is exactly the trust model that failed at
Ronin (5-of-9) and Harmony (2-of-5). Pontifex does not pretend otherwise.
Instead it bounds the failure: PontemWAR's mint authority on the Pons is
capped by its daily Limen. Total attestor compromise — every key stolen —
yields at most one Limen per day before the issuer calls
`setLimens(pontemWAR, 0, 0)` and the bleeding stops. Ronin lost $624M in
one transaction because nothing bounded the withdrawal. A PontemWAR
configured with a $1M daily Limen turns the same compromise into a $1M
incident.

## The composed route: Arweave <-> openBDK <-> everywhere

    AR (Arweave native)
        |  wARbridge attestors observe AR-side lock
        v
    PontemWAR.adventus(sigs)          EVM side: k-of-n verified mint
        |
        v
    Pons wAR (pwAR) on openBDK        sovereign, Limen-bounded
        |
        |  Omnipons.transire (tier 0)
        v
    PontemAgglayer -> AggLayer Unified Bridge -> any AggLayer chain

One hop of bounded k-of-n trust at the Arweave boundary, then zero-trust
pessimistic-proof transport everywhere the AggLayer reaches. The weak
link is quarantined at the edge and rate-limited; it never touches the
interior of the network.

Outbound is symmetric: burn pwAR via `PontemWAR.transire`, attestors
observe the Transitus event and release AR on the Arweave side.

## Fee flow

Every Omnipons transit through any Pontem — including PontemWAR — pays
the Troll. Tolls land in the Aerarium, which splits 70/30 (configurable)
between the custodiaFund (bridge maintenance, attestor infrastructure,
AR.IO gateway operation under the "bankon" ArNS name) and the
praemiaFund (openBDK ValidatorRegistry reward top-ups / DAIO treasury).
The toll that funds the wARbridge attestor set is collected by the same
golden-ratio formula that funds everything else: the phi watermark
appears on Arweave-bound crossings exactly as it does on AggLayer ones.

## Ecosystem wiring (per DELTAVERSE deployment standards)

- **DAIO governance**: the IDrawbridgeGate implementation is expected to
  be governed by the DAIO stack (WarCouncil emergency close,
  DeadmansSwitch automatic close, Senatus reopen vote).
- **x402 payments**: Arweave-side fulfillment and AR.IO gateway services
  gate access via x402 (Algorand implementation from parsec /
  parsec-wallet); the EVM-side toll and the Algorand-side x402 charge
  are independent revenue legs of the same maintenance economy.
- **chainmapping**: PontemWAR network IDs follow the allchain registry
  (agenticplace.pythai.net/allchain.html) for destinationNetwork codes.
- **Publication**: mindX publishes bridge telemetry and attestor health
  to rage.pythai.net.
- **Testing/deployment**: Foundry test suite (test/PontemWAR.t.sol
  covers threshold, replay, gate, and scheme dispatch); mainnet-only
  deployment per cypherpunk2048.
