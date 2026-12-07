// sdk/js/quote-logic.mjs — PURE quote / status logic (no RPC). Mirrors sdk/python/spinbridge/logic.py
// exactly; both are pinned by sdk/vectors.json + their selftests. Amounts are bigint base units.
import { getAddress, ZeroAddress } from '../../relayer/ethers.mjs';

export const REASONS = Object.freeze({
  UNKNOWN_PEER: 'unknown-peer',
  PEER_MISMATCH: 'peer-mismatch',
  UNKNOWN_ROUTE: 'unknown-route',
  ZERO_AMOUNT: 'zero-amount',
  SRC_PAUSED: 'src-paused',
  DST_PAUSED: 'dst-paused',
  SRC_BURN_LIMIT: 'src-burn-limit',
  DST_MINT_LIMIT: 'dst-mint-limit',
  NO_LOCKBOX: 'no-lockbox',
});

const isZero = (a) => !a || getAddress(a) === ZeroAddress;
const same = (a, b) => !isZero(a) && !isZero(b) && getAddress(a) === getAddress(b);

/**
 * quoteMath — decide deliverability from raw on-chain reads.
 * reads: { amount, srcPeer (peers[dst] on src), dstPeer (peers[src] on dst), srcBridge, dstBridge,
 *          srcRoute (routes[token][dst] on src), dstRoute (routes[dstToken][src] on dst), srcToken,
 *          srcPaused, dstPaused, srcBurnLimit, dstMintLimit, canonical, lockbox }
 */
export function quoteMath(r) {
  // No bridge fee: the amount arrives whole (the one BANKON fee, PHI, is native coin charged by SPINTRADE's route).
  const amount = BigInt(r.amount ?? 0n);
  const net = amount;
  const reasons = [];
  if (amount === 0n) reasons.push(REASONS.ZERO_AMOUNT);
  if (isZero(r.srcPeer)) reasons.push(REASONS.UNKNOWN_PEER);
  else if (!same(r.srcPeer, r.dstBridge)) reasons.push(REASONS.PEER_MISMATCH);
  if (!isZero(r.srcPeer) && !same(r.dstPeer, r.srcBridge)) reasons.push(REASONS.PEER_MISMATCH);
  if (isZero(r.srcRoute)) reasons.push(REASONS.UNKNOWN_ROUTE);
  else if (!same(r.dstRoute, r.srcToken)) reasons.push(REASONS.UNKNOWN_ROUTE);
  if (r.srcPaused) reasons.push(REASONS.SRC_PAUSED);
  if (r.dstPaused) reasons.push(REASONS.DST_PAUSED);
  if (r.srcBurnLimit !== undefined && net > BigInt(r.srcBurnLimit)) reasons.push(REASONS.SRC_BURN_LIMIT);
  if (r.dstMintLimit !== undefined && net > BigInt(r.dstMintLimit)) reasons.push(REASONS.DST_MINT_LIMIT);
  if (r.canonical && isZero(r.lockbox)) reasons.push(REASONS.NO_LOCKBOX);
  const uniq = [...new Set(reasons)];
  return { net, deliverable: uniq.length === 0, reasons: uniq };
}

/** etaSeconds — a documented ESTIMATE from the relayer's cadence, not a promise. */
export function etaSeconds({ srcConfirmations = 0, srcBlockTime = 12, dstBlockTime = 12, pollSeconds = 2 }) {
  return Number(srcConfirmations) * Number(srcBlockTime) + 2 * Number(pollSeconds) + Number(dstBlockTime);
}

/** statusOf — collapse raw observations into one status word. */
export function statusOf({ sent, delivered, attestations, threshold }) {
  if (delivered) return 'delivered';
  if (!sent) return 'unknown';
  if (attestations !== undefined && threshold !== undefined && attestations >= threshold) return 'attested';
  return 'sent';
}
