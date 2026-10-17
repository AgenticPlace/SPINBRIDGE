# SPINBRIDGE — test results (evidence)

Captured 2026-10-17 on this machine. Toolchain: forge 0.3.0 (70cd140 2025-01-09T00:22:40.739756632Z); node v24.20.0; OpenZeppelin 5.0.2; forge-std 1.15.0; solc 0.8.24, evm_version=london (single deployable artifact).

Re-captured after R1-P0: **no bridge fee** (feeBps / FEE_COLLECTOR / quoteFee removed) and **`bytes32 payloadHash` in the signed Message** (`sendWithPayload`, `sendCanonicalWithPayload`).

Reproduce: `cd contracts && bash scripts/link-libs.sh && forge test` · `node relayer/selftest.mjs` · `node sdk/js/selftest.mjs` · `python3 -m pytest sdk/python -q` · `bash scripts/e2e-anvil.sh` · `ASSET=xwar bash scripts/e2e-anvil.sh` — CI (`.github/workflows/ci.yml`) runs all of these on every push.

## 1. forge test — 52/52 (token 22 · bridge 27 · fuzz 3 × 512 runs)

```

Ran 22 tests for test/SpinXERC20.t.sol:SpinXERC20Test
[PASS] testBridgeCannotExceedMintLimit() (gas: 24131)
[PASS] testBridgeLimitsAreInTokenBaseUnitsRegardlessOfDecimals() (gas: 1652430)
[PASS] testBridgeMintsWithinLimit() (gas: 77582)
[PASS] testBurnConsumesBurnLimit() (gas: 92892)
[PASS] testBurnRequiresAllowanceWhenCallerIsNotUser() (gas: 78556)
[PASS] testDecimalsAreConstructorSetAndInTheAddress() (gas: 1486108)
[PASS] testDifferentNameSameSymbolIsADifferentAddress() (gas: 56615)
[PASS] testFactoryPredictsDeployedAddress() (gas: 1454137)
[PASS] testInvalidOwnerRejected() (gas: 17311)
[PASS] testLimitRefillsLinearlyOverOneDay() (gas: 76768)
[PASS] testLimitsTooHighReverts() (gas: 15526)
[PASS] testLockboxCanOnlyBeSetOnce() (gas: 1997546)
[PASS] testLockboxWithdrawReleasesCollateral() (gas: 1192675)
[PASS] testLockboxWraps12DecimalCanonicalOneToOneInBaseUnits() (gas: 2601779)
[PASS] testLockboxWrapsAndBypassesLimits() (gas: 1164270)
[PASS] testOnlyFactoryCanSetLockbox() (gas: 8967)
[PASS] testOnlyOwnerSetsLimits() (gas: 58793)
[PASS] testOnlyTokenOwnerCanDeployLockbox() (gas: 493991)
[PASS] testOwnerIsTheIntendedOwnerNotFactory() (gas: 12951)
[PASS] testSaltIsBoundToDeployer_frontRunIsolation() (gas: 1490736)
[PASS] testSameSaltSameParamsWouldCollide() (gas: 1040430345)
[PASS] testUnknownBridgeHasZeroLimit() (gas: 21984)
Suite result: ok. 22 passed; 0 failed; 0 skipped; finished in 22.26ms (16.60ms CPU time)

Ran 27 tests for test/SpinBridge.t.sol:SpinBridgeTest
[PASS] test_badSignatureBytes_and_malleatedS_revert() (gas: 253008)
[PASS] test_belowThreshold_reverts() (gas: 153326)
[PASS] test_deliver_isPermissionless() (gas: 273201)
[PASS] test_digestVector_matchesRelayer() (gas: 19260)
[PASS] test_duplicateSigner_reverts() (gas: 169462)
[PASS] test_epochBump_invalidatesOldSigs_sameOpIdReattested() (gas: 379508)
[PASS] test_happyPath_AtoB() (gas: 283842)
[PASS] test_noFee_amountArrivesWhole() (gas: 273736)
[PASS] test_nonAttesterSigner_reverts() (gas: 178939)
[PASS] test_overBurnLimit_reverts() (gas: 96810)
[PASS] test_overMintLimit_reverts() (gas: 264042)
[PASS] test_ownable2Step_handoff() (gas: 40316)
[PASS] test_ownerOnlySetters_andAttesterBounds() (gas: 1164117)
[PASS] test_pause_blocksBothPaths_guardianCanPauseNotUnpause() (gas: 332055)
[PASS] test_replay_reverts() (gas: 281739)
[PASS] test_roundTrip_BtoA() (gas: 436828)
[PASS] test_sendCanonical_feeOnTransferCanonical_creditsDelta() (gas: 1490044)
[PASS] test_sendCanonical_lockAndBurnInOneTx() (gas: 1263078)
[PASS] test_sendWithPayload_hashIsSignedAndCarried() (gas: 306926)
[PASS] test_send_requiresAllowance() (gas: 58401)
[PASS] test_send_zeroInputs_revert() (gas: 62657)
[PASS] test_tooManySignatures_reverts() (gas: 332012)
[PASS] test_unknownPeer_reverts() (gas: 176317)
[PASS] test_unroutedToken_reverts() (gas: 222943)
[PASS] test_unsortedSigners_reverts() (gas: 178609)
[PASS] test_wrongDstBridge_reverts() (gas: 151858)
[PASS] test_wrongDstChain_reverts() (gas: 151836)
Suite result: ok. 27 passed; 0 failed; 0 skipped; finished in 1.18s (114.05ms CPU time)

Ran 3 tests for test/SpinBridge.fuzz.t.sol:SpinBridgeFuzzTest
[PASS] testFuzz_amountsLimits(uint96,uint96) (runs: 512, μ: 5506755, ~: 5511999)
[PASS] testFuzz_opIdUnique(uint256,uint256,uint256,uint256,address,address) (runs: 512, μ: 4061, ~: 4061)
[PASS] testFuzz_quorum(uint8,uint8,uint8) (runs: 512, μ: 5586147, ~: 5554129)
Suite result: ok. 3 passed; 0 failed; 0 skipped; finished in 1.36s (2.52s CPU time)

Ran 3 test suites in 1.36s (2.55s CPU time): 52 tests passed, 0 failed, 0 skipped (52 total tests)
```

## 2. relayer selftest — 43/43 (pure logic; digest/opId vectors, incl. a payloadHash vector, pinned against the forge test)

```
vectors (must equal the forge test)
  ok   MESSAGE_TYPEHASH
  ok   digest vector
  ok   opId vector
  ok   epoch changes the digest
  ok   chainId changes the digest (domain)
  ok   bridge changes the digest (domain)
  ok   payloadHash changes the digest (a swap order is signed)
  ok   digest vector with a payload
normalize / json
  ok   amount is bigint
  ok   addresses checksummed
  ok   json round-trip amount
  ok   missing field throws
  ok   a payloadHash that is not 32 bytes throws
signing round trip
  ok   sig1 recovers signer 1
  ok   sig under epoch 1 does not verify under epoch 2
sort / dedup / quorum
  ok   dedup by signer
  ok   ascending order
  ok   non-attesters dropped
  ok   quorum takes exactly threshold
  ok   quorum null when short
planDeliver
  ok   happy → deliver
  ok   exactly threshold sigs
  ok   opId
  ok   wrong dst chain
  ok   wrong dst bridge
  ok   no peer
  ok   wrong peer
  ok   wrong route
  ok   zero amount
  ok   delivered
  ok   paused → wait
  ok   epoch mismatch → wait
  ok   over mint limit → wait
  ok   insufficient → wait
  ok   non-attester sigs do not count
config / cursor
  ok   good config
  ok   duplicate chainId
  ok   bad rpc
  ok   bad bridge address
  ok   threshold 0
  ok   keys in config rejected
  ok   cursor respects confirmations
  ok   no work at head

43 passed, 0 failed
```

## 3. e2e on two anvil chains — 34/34 + SDK live (JS 12/12, Python) — both asset families

xSCI (18 dec):

```
────────────────────────────────────────────────────────────────────────
SPINBRIDGE e2e: 34/34 passed
  PASS  factory address identical on A and B
  PASS  token address identical on A and B
  PASS  bridge address identical on A and B
  PASS  EIP-712 domain separators differ per chain
  PASS  peers wired both ways
  PASS  routes wired both ways
  PASS  lockbox registered on A (canonical chain)
  PASS  sendCanonical emitted Sent with expected opId
  PASS  canonical locked in lockbox
  PASS  no xSCI stranded on bridge A
  PASS  no standing canonical allowance bridge→lockbox
  PASS  relayer dry-run does not deliver
  PASS  relayer --live delivers A→B
  PASS  bob received 100 xSCI on B
  PASS  B mint limit consumed by exactly 100
  PASS  hashMessage on B == local digest
  PASS  replay refused (AlreadyDelivered)
  PASS  1 signature refused (InsufficientSignatures)
  PASS  signatures under chain A domain refused on B
  PASS  over-limit send refused (burn limit)
  PASS  relayer delivers second message
  PASS  relayer delivers B→A round trip
  PASS  alice has 40 xSCI on A
  PASS  lockbox.withdraw returns canonical 1:1
  PASS  lockbox holds exactly what is still bridged out (65)
  PASS  sendCanonicalWithPayload: Sent carries the payloadHash
  PASS  sigs over a stripped payloadHash refused
  PASS  relayer delivers the payload message (hash attested end to end)
  PASS  no bridge fee: the whole amount arrives (bob 65+2 = 67)
  PASS  attestations pooled under epoch 1
  PASS  epoch bumped to 2
  PASS  stale epoch-1 sigs refused after rotation
  PASS  re-attested under epoch 2 and delivered (same opId)
  PASS  bob final balance 100+5-40+2+1 = 68 xSCI on B
▶ SDK live tests (JS, then Python if pytest is available)
PASS  sdk-js: quote canonical A→B deliverable
PASS  sdk-js: no bridge fee: net == amount
PASS  sdk-js: quote reports decimals + route
PASS  sdk-js: quote eta is a positive estimate
PASS  sdk-js: unrouted token → unknown-route
PASS  sdk-js: over burn limit → src-burn-limit
PASS  sdk-js: buildSend returns unsigned approve + send
PASS  sdk-js: send() returns opId + parsed message
PASS  sdk-js: status: sent, not delivered
PASS  sdk-js: relayer pass ok
PASS  sdk-js: waitDelivered → delivered with tx
PASS  sdk-js: status sees the attestation pool
sdk-js: 12/12 passed
....................                                                     [100%]
20 passed in 0.69s
```

xwAR (12 dec):

```
────────────────────────────────────────────────────────────────────────
SPINBRIDGE e2e: 34/34 passed
  PASS  factory address identical on A and B
  PASS  token address identical on A and B
  PASS  bridge address identical on A and B
  PASS  EIP-712 domain separators differ per chain
  PASS  peers wired both ways
  PASS  routes wired both ways
  PASS  lockbox registered on A (canonical chain)
  PASS  sendCanonical emitted Sent with expected opId
  PASS  canonical locked in lockbox
  PASS  no xSCI stranded on bridge A
  PASS  no standing canonical allowance bridge→lockbox
  PASS  relayer dry-run does not deliver
  PASS  relayer --live delivers A→B
  PASS  bob received 100 xSCI on B
  PASS  B mint limit consumed by exactly 100
  PASS  hashMessage on B == local digest
  PASS  replay refused (AlreadyDelivered)
  PASS  1 signature refused (InsufficientSignatures)
  PASS  signatures under chain A domain refused on B
  PASS  over-limit send refused (burn limit)
  PASS  relayer delivers second message
  PASS  relayer delivers B→A round trip
  PASS  alice has 40 xSCI on A
  PASS  lockbox.withdraw returns canonical 1:1
  PASS  lockbox holds exactly what is still bridged out (65)
  PASS  sendCanonicalWithPayload: Sent carries the payloadHash
  PASS  sigs over a stripped payloadHash refused
  PASS  relayer delivers the payload message (hash attested end to end)
  PASS  no bridge fee: the whole amount arrives (bob 65+2 = 67)
  PASS  attestations pooled under epoch 1
  PASS  epoch bumped to 2
  PASS  stale epoch-1 sigs refused after rotation
  PASS  re-attested under epoch 2 and delivered (same opId)
  PASS  bob final balance 100+5-40+2+1 = 68 xSCI on B
▶ SDK live tests (JS, then Python if pytest is available)
PASS  sdk-js: quote canonical A→B deliverable
PASS  sdk-js: no bridge fee: net == amount
PASS  sdk-js: quote reports decimals + route
PASS  sdk-js: quote eta is a positive estimate
PASS  sdk-js: unrouted token → unknown-route
PASS  sdk-js: over burn limit → src-burn-limit
PASS  sdk-js: buildSend returns unsigned approve + send
PASS  sdk-js: send() returns opId + parsed message
PASS  sdk-js: status: sent, not delivered
PASS  sdk-js: relayer pass ok
PASS  sdk-js: waitDelivered → delivered with tx
PASS  sdk-js: status sees the attestation pool
sdk-js: 12/12 passed
....................                                                     [100%]
20 passed in 0.64s
```

## 3b. SDK unit tests

```
node sdk/js/selftest.mjs → 63 passed, 0 failed
python3 -m pytest sdk/python -q → 19 passed, 1 skipped in 0.44s
```

## 4. gas snapshot

See `contracts/.gas-snapshot` (`forge snapshot`). Headline: `test_happyPath_AtoB` (send + 3-of-5 deliver + mint) ≈ 283842 gas end-to-end in the harness (was 286456 with the fee path).
