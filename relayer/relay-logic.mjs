// relay-logic.mjs — SPINBRIDGE attester/relayer decision logic. PURE: no RPC, no keys, no I/O.
// Everything here is unit-tested by selftest.mjs and mirrors what SpinBridge.sol enforces on-chain:
//   digest()      == SpinBridge.hashMessage(m, epoch)      (EIP-712, DESTINATION domain)
//   opIdOf()      == SpinBridgeMessage.opIdOf              (keccak256(abi.encode(srcChainId, srcBridge, nonce)))
//   planDeliver() == the pre-flight of every check `deliver` performs, in the same order, so a
//                    relayer never submits a transaction the contract would revert.
import { TypedDataEncoder, AbiCoder, keccak256, getAddress, isAddress, ZeroAddress } from './ethers.mjs';

export const DOMAIN_NAME = 'SpinBridge';
export const DOMAIN_VERSION = '1';

/** The exact typed-data struct attesters sign (matches SpinBridgeMessage.MESSAGE_TYPEHASH). */
export const TYPES = {
  SpinBridgeMessage: [
    { name: 'srcChainId', type: 'uint256' },
    { name: 'srcBridge', type: 'address' },
    { name: 'dstChainId', type: 'uint256' },
    { name: 'dstBridge', type: 'address' },
    { name: 'srcToken', type: 'address' },
    { name: 'dstToken', type: 'address' },
    { name: 'sender', type: 'address' },
    { name: 'recipient', type: 'address' },
    { name: 'amount', type: 'uint256' },
    { name: 'nonce', type: 'uint256' },
    { name: 'payloadHash', type: 'bytes32' },
    { name: 'epoch', type: 'uint64' },
  ],
};

export const MESSAGE_FIELDS = ['srcChainId', 'srcBridge', 'dstChainId', 'dstBridge', 'srcToken', 'dstToken', 'sender', 'recipient', 'amount', 'nonce', 'payloadHash'];

/** EIP-712 domain of the DESTINATION bridge — chainId + verifyingContract bind a signature to one bridge on one chain. */
export function domainFor(chainId, bridge) {
  return { name: DOMAIN_NAME, version: DOMAIN_VERSION, chainId: BigInt(chainId), verifyingContract: getAddress(bridge) };
}

/** keccak256 of the encoded MESSAGE_TYPEHASH string — pinned against the Solidity constant. */
export function messageTypehash() {
  return keccak256(new TextEncoder().encode(TypedDataEncoder.from(TYPES).encodeType('SpinBridgeMessage')));
}

/** The digest ≥threshold attesters must sign; equals SpinBridge.hashMessage(m, epoch) on the destination. */
export function digest(m, epoch, dstChainId, dstBridge) {
  return TypedDataEncoder.hash(domainFor(dstChainId, dstBridge), TYPES, { ...normalizeMessage(m), epoch: BigInt(epoch) });
}

/** The typed value to pass to wallet.signTypedData(domain, TYPES, value). */
export function typedValue(m, epoch) {
  return { ...normalizeMessage(m), epoch: BigInt(epoch) };
}

/** opId = keccak256(abi.encode(uint256 srcChainId, address srcBridge, uint256 nonce)). */
export function opIdOf(srcChainId, srcBridge, nonce) {
  return keccak256(AbiCoder.defaultAbiCoder().encode(['uint256', 'address', 'uint256'], [BigInt(srcChainId), getAddress(srcBridge), BigInt(nonce)]));
}

/** Coerce a decoded `Sent` event / JSON blob into a canonical Message (checksummed addresses, bigint numbers). */
export function normalizeMessage(raw) {
  const m = {};
  for (const f of MESSAGE_FIELDS) {
    if (raw[f] === undefined || raw[f] === null) throw new Error(`message missing field ${f}`);
    if (f === 'payloadHash') {
      // 0x0…0 for a plain transfer; for a swap-on-arrival route the hash of the order the recipient settles
      const h = String(raw[f]).toLowerCase();
      if (!/^0x[0-9a-f]{64}$/.test(h)) throw new Error(`payloadHash must be 32 bytes, got ${raw[f]}`);
      m[f] = h;
      continue;
    }
    m[f] = /Id$|^amount$|^nonce$/.test(f) ? BigInt(raw[f]) : getAddress(String(raw[f]));
  }
  return m;
}

/** JSON-safe form (bigint → decimal string) for the state file. */
export function messageToJson(m) {
  const o = {};
  for (const f of MESSAGE_FIELDS) o[f] = typeof m[f] === 'bigint' ? m[f].toString() : m[f];
  return o;
}

/**
 * Sort {signer, sig} entries by signer address ascending (as `deliver` requires), drop duplicates and
 * anyone not in `isAttester` (a Set of checksummed addresses; if omitted nothing is dropped).
 */
export function sortAndDedupSigs(entries, isAttester) {
  const seen = new Set();
  const out = [];
  for (const e of entries) {
    const a = getAddress(e.signer);
    if (seen.has(a)) continue;
    if (isAttester && !isAttester.has(a)) continue;
    seen.add(a);
    out.push({ signer: a, sig: e.sig });
  }
  out.sort((x, y) => (BigInt(x.signer) < BigInt(y.signer) ? -1 : 1));
  return out;
}

/** Take exactly `threshold` sorted signatures (the cheapest valid quorum), or null if not enough. */
export function selectQuorum(sorted, threshold) {
  if (sorted.length < threshold) return null;
  return sorted.slice(0, threshold);
}

/**
 * planDeliver — decide whether an opId is deliverable RIGHT NOW on the destination and with which sigs.
 * ctx (all read from the destination chain by the caller):
 *   { chainId, bridge, delivered, paused, peer, route, epoch, threshold, attesters:Set, mintCurrentLimit }
 * pool: { message, epoch, sigs: {signerAddr: sigHex} } as stored by the attester role.
 * Returns { act: 'deliver'|'skip'|'wait', reason, sigs?, opId }.
 */
export function planDeliver(pool, ctx) {
  const m = normalizeMessage(pool.message);
  const opId = opIdOf(m.srcChainId, m.srcBridge, m.nonce);
  const skip = (reason) => ({ act: 'skip', reason, opId });
  const wait = (reason) => ({ act: 'wait', reason, opId });

  if (m.dstChainId !== BigInt(ctx.chainId)) return skip('wrong-destination-chain');
  if (getAddress(ctx.bridge) !== m.dstBridge) return skip('wrong-destination-bridge');
  if (!ctx.peer || ctx.peer === ZeroAddress || getAddress(ctx.peer) !== m.srcBridge) return skip('unknown-peer');
  if (!ctx.route || ctx.route === ZeroAddress || getAddress(ctx.route) !== m.srcToken) return skip('unknown-route');
  if (m.amount === 0n || m.recipient === ZeroAddress) return skip('zero-input');
  if (ctx.delivered) return skip('already-delivered');
  if (ctx.paused) return wait('paused');
  if (BigInt(pool.epoch) !== BigInt(ctx.epoch)) return wait('epoch-mismatch (re-attest under current epoch)');
  if (ctx.mintCurrentLimit !== undefined && BigInt(ctx.mintCurrentLimit) < m.amount) return wait('mint-limit (refills over 24h)');

  const entries = Object.entries(pool.sigs || {}).map(([signer, sig]) => ({ signer, sig }));
  const sorted = sortAndDedupSigs(entries, ctx.attesters);
  const quorum = selectQuorum(sorted, Number(ctx.threshold));
  if (!quorum) return wait(`insufficient-signatures ${sorted.length}/${ctx.threshold}`);
  return { act: 'deliver', reason: 'quorum', opId, message: m, sigs: quorum.map((q) => q.sig), signers: quorum.map((q) => q.signer) };
}

/** Validate a relayer config object; returns a list of problems (empty = ok). */
export function validateConfig(cfg) {
  const errs = [];
  if (!cfg || typeof cfg !== 'object') return ['config is not an object'];
  if (!Number.isInteger(cfg.threshold) || cfg.threshold < 1) errs.push('threshold must be an integer ≥ 1');
  if (!Array.isArray(cfg.chains) || cfg.chains.length < 2) errs.push('chains must list at least 2 chains');
  const ids = new Set();
  for (const c of cfg.chains || []) {
    if (!Number.isInteger(c.chainId)) errs.push(`chain ${c.name ?? '?'}: chainId must be an integer`);
    if (ids.has(c.chainId)) errs.push(`duplicate chainId ${c.chainId}`);
    ids.add(c.chainId);
    if (typeof c.rpc !== 'string' || !/^https?:\/\//.test(c.rpc)) errs.push(`chain ${c.chainId}: rpc must be an http(s) url`);
    if (!isAddress(c.bridge || '')) errs.push(`chain ${c.chainId}: bridge must be an address`);
    if (c.fromBlock !== undefined && !(Number.isInteger(c.fromBlock) && c.fromBlock >= 0)) errs.push(`chain ${c.chainId}: fromBlock must be a non-negative integer`);
  }
  if (cfg.pollIntervalMs !== undefined && !(Number.isInteger(cfg.pollIntervalMs) && cfg.pollIntervalMs >= 100)) errs.push('pollIntervalMs must be ≥ 100');
  if (cfg.confirmations !== undefined && !(Number.isInteger(cfg.confirmations) && cfg.confirmations >= 0)) errs.push('confirmations must be ≥ 0');
  if (typeof cfg.stateFile !== 'string' || !cfg.stateFile) errs.push('stateFile must be a path');
  if (cfg.petrolstation !== undefined && !(typeof cfg.petrolstation === 'string' && /^https?:\/\//.test(cfg.petrolstation))) errs.push('petrolstation must be an http(s) url to latest.json');
  for (const c of cfg.chains || []) {
    if (c.maxGasGwei !== undefined && !(typeof c.maxGasGwei === 'number' && c.maxGasGwei > 0)) errs.push(`chain ${c.chainId}: maxGasGwei must be a positive number`);
    if (c.maxLogRange !== undefined && !(Number.isInteger(c.maxLogRange) && c.maxLogRange >= 1)) errs.push(`chain ${c.chainId}: maxLogRange must be an integer ≥ 1 (blocks per eth_getLogs call)`);
  }
  for (const k of ['attesterKeys', 'relayerKey', 'privateKey', 'keys']) if (k in (cfg || {})) errs.push(`config must not contain keys (${k}) — use env SPINBRIDGE_ATTESTER_PKS / SPINBRIDGE_RELAYER_PK`);
  return errs;
}

/** Next scan cursor: never re-scan below `confirmations` behind the head. */
export function nextCursor(lastScanned, head, confirmations) {
  const safeHead = Math.max(0, head - (confirmations || 0));
  return { from: lastScanned + 1, to: safeHead, hasWork: safeHead >= lastScanned + 1 };
}

/** Blocks asked for in one eth_getLogs call unless the chain's config says otherwise (`maxLogRange`). */
export const DEFAULT_LOG_RANGE = 2000;
/** Calls one pass may spend catching up on one chain; the rest waits for the next pass (the cursor is kept). */
export const MAX_LOG_CALLS_PER_PASS = 40;

/**
 * Read logs over [from, to] in windows a public rpc will answer. Public endpoints cap eth_getLogs (Base Sepolia's
 * answers 200 blocks at most; others cap by time or by result size), so one call over a long gap fails, and a
 * relayer that was down for an hour would never catch up. A refused window is halved and retried (an rpc that
 * names its cap, "limited to a 200 range", is taken at its word); the window that works is returned so the
 * caller can keep it for the next pass. A window of `minRange` that still fails is a real error and is thrown.
 * Nothing is skipped: `scannedTo` is the last block actually read, and the caller's cursor moves only that far.
 * @param {(from:number, to:number) => Promise<any[]>} getLogs
 * @param {{range?:number, minRange?:number, maxCalls?:number, onShrink?:(range:number, why:string)=>void}} o
 * @returns {Promise<{logs:any[], scannedTo:number, range:number, done:boolean}>}
 */
export async function scanLogs(getLogs, from, to, o = {}) {
  let range = Math.max(1, o.range ?? DEFAULT_LOG_RANGE);
  const minRange = Math.max(1, o.minRange ?? 1), maxCalls = o.maxCalls ?? MAX_LOG_CALLS_PER_PASS;
  const logs = [];
  let cur = from, calls = 0;
  while (cur <= to && calls < maxCalls) {
    const end = Math.min(to, cur + range - 1);
    calls++;
    try {
      logs.push(...(await getLogs(cur, end)));
      cur = end + 1;
    } catch (e) {
      if (end - cur + 1 <= minRange) throw e;
      const why = String((e && (e.shortMessage || e.message)) || e);
      const named = /limited to an? (\d+)/i.exec(why);
      const next = named && Number(named[1]) < end - cur + 1 ? Number(named[1]) : Math.floor((end - cur + 1) / 2);
      range = Math.max(minRange, next);
      if (o.onShrink) o.onShrink(range, why.slice(0, 120));
    }
  }
  return { logs, scannedTo: cur - 1, range, done: cur > to };
}

/**
 * The petrolstation's view of a destination chain before a delivery (DeltaVerse services/petrolstation,
 * GET /petrolstation/latest.json). Diagnostics always; a gate only when the chain sets maxGasGwei:
 *   no petrolstation data → go (the gate never blocks on missing data, it only reports it)
 *   gas ≤ cap → go;  gas > cap → wait (the opId stays pooled and is retried next pass)
 * @param {object|null} petrol  latest.json, or null
 * @param {number} chainId
 * @param {number|undefined} maxGasGwei
 * @returns {{act: 'go'|'wait', gasGwei: number|null, blockTimeS: number|null, ageS: number|null, reason: string}}
 */
export function gasGate(petrol, chainId, maxGasGwei) {
  const c = petrol && petrol.chains && petrol.chains[String(chainId)];
  const wei = c && c.latest && c.latest.rpc && c.latest.rpc.gas_price;
  if (!wei) return { act: 'go', gasGwei: null, blockTimeS: null, ageS: null, reason: 'no petrolstation data for this chain' };
  const gasGwei = Number(BigInt(wei)) / 1e9;
  const view = { gasGwei, blockTimeS: c.block_time_s ?? null, ageS: c.gas_age_s ?? null };
  if (maxGasGwei !== undefined && gasGwei > maxGasGwei) return { act: 'wait', ...view, reason: `gas ${gasGwei} gwei > cap ${maxGasGwei}` };
  return { act: 'go', ...view, reason: maxGasGwei === undefined ? 'no cap' : `gas ${gasGwei} gwei ≤ cap ${maxGasGwei}` };
}

// ---- deliveries that land: start at the node's fees, replace (same nonce, +15%) while not mined, never past a cap
//
// A delivery is not an emergency (the guard's pause is): it starts at the node's suggested fees and only climbs when
// the chain is busy. Replacement keeps the nonce, so at most one version lands; a chain's maxGasGwei caps the climb.

/**
 * Gas headroom over an estimate: +25 %. SpinXERC20's rate limits store block.timestamp on every mint and burn, so a
 * transaction estimated in one second and mined in the next can need more gas than estimated (a no-op SSTORE becomes
 * a write) — sent with the bare estimate it runs out of gas about one time in six. Unused gas is not charged.
 */
export const GAS_HEADROOM_BPS = 2500n;
export const withHeadroom = (estimate) => (BigInt(estimate) * (10_000n + GAS_HEADROOM_BPS) + 9_999n) / 10_000n;

/** How long to wait for a delivery before replacing it: 6 blocks of the chain (petrolstation's block time), ≥ 10 s. */
export function relayWindowMs(blockTimeS) {
  const bt = Number(blockTimeS) > 0 ? Number(blockTimeS) : 12;
  return Math.max(10_000, Math.round(6 * bt * 1000));
}

/** Every fee +pct% (nodes want ≥ 10–12.5% for a same-nonce replacement), rounded up. */
export function bumpFees(f, pct = 15n) {
  const up = (x) => (x * (100n + pct) + 99n) / 100n;
  return Object.fromEntries(Object.entries(f).map(([k, v]) => [k, up(v)]));
}

/** Clamp fees to a chain's maxGasGwei (undefined = no cap). `capped` = the cap bit, so the climb stops there. */
export function capFees(f, maxGasGwei) {
  if (maxGasGwei === undefined) return { fees: f, capped: false };
  const cap = BigInt(Math.round(maxGasGwei * 1e9));
  const out = { ...f };
  let capped = false;
  for (const k of ['maxFeePerGas', 'gasPrice']) if (out[k] !== undefined && out[k] > cap) { out[k] = cap; capped = true; }
  if (out.maxPriorityFeePerGas !== undefined && out.maxFeePerGas !== undefined && out.maxPriorityFeePerGas > out.maxFeePerGas) out.maxPriorityFeePerGas = out.maxFeePerGas;
  return { fees: out, capped };
}
