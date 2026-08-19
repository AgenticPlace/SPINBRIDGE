# SPINBRIDGE — test results (evidence)

Captured 2026-08-19T03:42Z on this machine. Toolchain: forge 0.3.0 (70cd140 2025-01-09T00:22:40.739756632Z); node v24.19.0; OpenZeppelin 5.0.2; forge-std 1.15.0; solc 0.8.24, evm_version=london (single deployable artifact).

Reproduce: `cd contracts && bash scripts/link-libs.sh && forge test` · `node relayer/selftest.mjs` · `bash scripts/e2e-anvil.sh`

## 1. forge test — 48/48 (token 19 · bridge 26 · fuzz 3 × 512 runs) — re-captured after the factory audit

```
Ran 19 tests for test/SpinXERC20.t.sol:SpinXERC20Test
[PASS] testBridgeCannotExceedMintLimit() (gas: 24087)
[PASS] testBridgeMintsWithinLimit() (gas: 77538)
[PASS] testBurnConsumesBurnLimit() (gas: 92945)
[PASS] testBurnRequiresAllowanceWhenCallerIsNotUser() (gas: 78512)
[PASS] testDifferentNameSameSymbolIsADifferentAddress() (gas: 55577)
[PASS] testFactoryPredictsDeployedAddress() (gas: 1446498)
[PASS] testInvalidOwnerRejected() (gas: 17081)
[PASS] testLimitRefillsLinearlyOverOneDay() (gas: 76746)
[PASS] testLimitsTooHighReverts() (gas: 15526)
[PASS] testLockboxCanOnlyBeSetOnce() (gas: 1997633)
[PASS] testLockboxWithdrawReleasesCollateral() (gas: 1192653)
[PASS] testLockboxWrapsAndBypassesLimits() (gas: 1164337)
[PASS] testOnlyFactoryCanSetLockbox() (gas: 8945)
[PASS] testOnlyOwnerSetsLimits() (gas: 58621)
[PASS] testOnlyTokenOwnerCanDeployLockbox() (gas: 494080)
[PASS] testOwnerIsTheIntendedOwnerNotFactory() (gas: 12907)
[PASS] testSaltIsBoundToDeployer_frontRunIsolation() (gas: 1482625)
[PASS] testSameSaltSameParamsWouldCollide() (gas: 1040430340)
[PASS] testUnknownBridgeHasZeroLimit() (gas: 21962)
Suite result: ok. 19 passed; 0 failed; 0 skipped; finished in 25.23ms (18.45ms CPU time)

Ran 26 tests for test/SpinBridge.t.sol:SpinBridgeTest
[PASS] test_badSignatureBytes_and_malleatedS_revert() (gas: 255122)
[PASS] test_belowThreshold_reverts() (gas: 155952)
[PASS] test_deliver_isPermissionless() (gas: 275860)
[PASS] test_digestVector_matchesRelayer() (gas: 17699)
[PASS] test_duplicateSigner_reverts() (gas: 172077)
[PASS] test_epochBump_invalidatesOldSigs_sameOpIdReattested() (gas: 381754)
[PASS] test_feeAccounting() (gas: 2974454)
[PASS] test_happyPath_AtoB() (gas: 286456)
[PASS] test_nonAttesterSigner_reverts() (gas: 181454)
[PASS] test_overBurnLimit_reverts() (gas: 99106)
[PASS] test_overMintLimit_reverts() (gas: 266590)
[PASS] test_ownable2Step_handoff() (gas: 40401)
[PASS] test_ownerOnlySetters_andAttesterBounds() (gas: 1168113)
[PASS] test_pause_blocksBothPaths_guardianCanPauseNotUnpause() (gas: 332315)
[PASS] test_replay_reverts() (gas: 284296)
[PASS] test_roundTrip_BtoA() (gas: 441081)
[PASS] test_sendCanonical_feeOnTransferCanonical_creditsDelta() (gas: 1491467)
[PASS] test_sendCanonical_lockAndBurnInOneTx() (gas: 1264533)
[PASS] test_send_requiresAllowance() (gas: 60719)
[PASS] test_send_zeroInputs_revert() (gas: 62751)
[PASS] test_tooManySignatures_reverts() (gas: 334568)
[PASS] test_unknownPeer_reverts() (gas: 179053)
[PASS] test_unroutedToken_reverts() (gas: 225561)
[PASS] test_unsortedSigners_reverts() (gas: 181245)
[PASS] test_wrongDstBridge_reverts() (gas: 154622)
[PASS] test_wrongDstChain_reverts() (gas: 154491)
Suite result: ok. 26 passed; 0 failed; 0 skipped; finished in 105.44ms (111.17ms CPU time)

Ran 3 tests for test/SpinBridge.fuzz.t.sol:SpinBridgeFuzzTest
[PASS] testFuzz_amountsFeesLimits(uint96,uint16,uint96) (runs: 512, μ: 5812997, ~: 5816830)
[PASS] testFuzz_opIdUnique(uint256,uint256,uint256,uint256,address,address) (runs: 512, μ: 4061, ~: 4061)
[PASS] testFuzz_quorum(uint8,uint8,uint8) (runs: 512, μ: 5809963, ~: 5791703)
Suite result: ok. 3 passed; 0 failed; 0 skipped; finished in 1.56s (2.92s CPU time)

Ran 3 test suites in 1.56s (1.69s CPU time): 48 tests passed, 0 failed, 0 skipped (48 total tests)
```

## 2. relayer selftest — 40/40 (pure logic; digest/opId vectors pinned against the forge test)

```
vectors (must equal the forge test)
  ok   MESSAGE_TYPEHASH
  ok   digest vector
  ok   opId vector
  ok   epoch changes the digest
  ok   chainId changes the digest (domain)
  ok   bridge changes the digest (domain)
normalize / json
  ok   amount is bigint
  ok   addresses checksummed
  ok   json round-trip amount
  ok   missing field throws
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

40 passed, 0 failed
```

## 3. e2e on two anvil chains — 30/30 (real forge deploy on both, real relayer process)

```
▶ starting anvil A (chain 31337 :8545) and B (chain 31338 :8546)
▶ deploying on A (canonical chain: mock SCIEN·TIFIC + lockbox)
▶ deploying on B (remote chain)
▶ running e2e assertions
PASS  factory address identical on A and B  — 0xD4afCc53446BCd79Af0652F97265CEB73228d2AE
PASS  token address identical on A and B  — 0x3D15d640a0c29001554a18490e2dD1876E385760
PASS  bridge address identical on A and B  — 0x6e9d269F75Bd77d5B168bE636C0d8a5FBeA3aE32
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
PASS  attestations pooled under epoch 1
PASS  epoch bumped to 2
PASS  stale epoch-1 sigs refused after rotation
PASS  re-attested under epoch 2 and delivered (same opId)  — re-attest observed
PASS  bob final balance 100+5-40+1 = 66 xSCI on B
```

## 4. gas snapshot

See `contracts/.gas-snapshot` (`forge snapshot`). Headline: `test_happyPath_AtoB` (send + 3-of-5 deliver + mint) ≈ 286456 gas end-to-end in the harness.
