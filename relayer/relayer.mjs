#!/usr/bin/env node
/*
 * relayer.mjs — the SPINBRIDGE off-chain half: ATTESTER role + RELAYER role, one process or many.
 *
 *   ATTESTER  watches every configured chain for SpinBridge.Sent(opId, dstChainId, recipient, Message),
 *             checks the DESTINATION would accept it (peer, route, epoch), signs the message under the
 *             destination's EIP-712 domain with each key in SPINBRIDGE_ATTESTER_PKS, and appends the
 *             signature(s) to the attestation pool in the state file.
 *   RELAYER   for every pooled opId with ≥ threshold signatures under the destination's CURRENT epoch,
 *             preflights `deliver` with eth_call, then (only with --live) submits it signed by
 *             SPINBRIDGE_RELAYER_PK. Delivery is permissionless on-chain; anyone may relay.
 *
 *   node relayer.mjs                      # DRY-RUN (default): read, decide, log — no keys needed for relayer role
 *   node relayer.mjs --once               # one pass then exit (cron/CI/e2e)
 *   node relayer.mjs --role attester      # attester|relayer|both (default both)
 *   CONFIG=./config.json node relayer.mjs --live   # EXECUTE (needs env keys)
 *
 * Keys via env ONLY: SPINBRIDGE_ATTESTER_PKS (comma list) and SPINBRIDGE_RELAYER_PK. Never in config.
 * Or no key at all in this process: SPINBRIDGE_ATTESTER_ACCOUNTS / SPINBRIDGE_RELAYER_ACCOUNT name addresses whose
 * keys the node at each chain's rpc holds, and the node signs (local anvil runs work this way).
 * The pool is a plain JSON file so N independent attester processes can share it through any
 * transport (file sync, HTTP, a queue) — the relayer only needs (message, epoch, {signer: sig}).
 * Decision logic is the pure, unit-tested relay-logic.mjs.
 */
import { readFileSync, writeFileSync, existsSync, renameSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import { JsonRpcProvider, Wallet, Contract, getAddress, ZeroAddress, verifyTypedData } from './ethers.mjs';
import { sendUntilMined } from './send.mjs';
import {
  TYPES, domainFor, typedValue, digest, opIdOf, normalizeMessage, messageToJson, planDeliver, validateConfig, nextCursor, gasGate, scanLogs,
} from './relay-logic.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const flag = (f) => argv.includes(f);
const opt = (f, d) => { const i = argv.indexOf(f); return i >= 0 && argv[i + 1] ? argv[i + 1] : d; };
const LIVE = flag('--live');
const ONCE = flag('--once');
const ROLE = opt('--role', 'both');
const CFG_PATH = resolve(process.env.CONFIG || opt('--config', resolve(HERE, 'config.json')));

const BRIDGE_ABI = [
  'event Sent(bytes32 indexed opId, uint256 indexed dstChainId, address indexed recipient, (uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash) message)',
  'event Delivered(bytes32 indexed opId, uint256 indexed srcChainId, address indexed recipient, address dstToken, uint256 amount)',
  'function deliver((uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash) m, bytes[] sigs)',
  'function hashMessage((uint256 srcChainId,address srcBridge,uint256 dstChainId,address dstBridge,address srcToken,address dstToken,address sender,address recipient,uint256 amount,uint256 nonce,bytes32 payloadHash) m, uint64 epoch) view returns (bytes32)',
  'function delivered(bytes32) view returns (bool)',
  'function paused() view returns (bool)',
  'function peers(uint256) view returns (address)',
  'function routes(address,uint256) view returns (address)',
  'function attesterEpoch() view returns (uint64)',
  'function threshold() view returns (uint256)',
  'function attesters() view returns (address[])',
  'function isAttester(address) view returns (bool)',
];
const XERC20_ABI = ['function mintingCurrentLimitOf(address) view returns (uint256)'];

const log = (...a) => console.log(new Date().toISOString(), ...a);

function loadCfg() {
  if (!existsSync(CFG_PATH)) throw new Error(`config not found: ${CFG_PATH} (copy config.example.json)`);
  const cfg = JSON.parse(readFileSync(CFG_PATH, 'utf8'));
  const errs = validateConfig(cfg);
  if (errs.length) throw new Error('bad config:\n  - ' + errs.join('\n  - '));
  cfg.stateFile = resolve(dirname(CFG_PATH), cfg.stateFile);
  return cfg;
}
function loadState(cfg) {
  if (existsSync(cfg.stateFile)) return JSON.parse(readFileSync(cfg.stateFile, 'utf8'));
  return { cursors: {}, attestations: {}, delivered: {} };
}
function saveState(cfg, st) {
  const tmp = cfg.stateFile + '.tmp';
  writeFileSync(tmp, JSON.stringify(st, null, 2));
  renameSync(tmp, cfg.stateFile);
}

async function main() {
  const cfg = loadCfg();
  const st = loadState(cfg);
  const chains = new Map();
  for (const c of cfg.chains) {
    const provider = new JsonRpcProvider(c.rpc, c.chainId, { staticNetwork: true, cacheTimeout: -1 }) // cacheTimeout -1: instamine chains (anvil) outrun ethers' 250ms perform cache;
    chains.set(c.chainId, { ...c, provider, bridge: new Contract(getAddress(c.bridge), BRIDGE_ABI, provider) });
  }
  const list = (v) => (v || '').split(',').map((s) => s.trim()).filter(Boolean);
  // An attester is {address, sign(dst, domain, types, value)}. Two ways to sign, never both needed:
  //   SPINBRIDGE_ATTESTER_PKS       keys in this process's environment
  //   SPINBRIDGE_ATTESTER_ACCOUNTS  addresses only: the node at the destination's rpc holds the key and signs
  //                                 (eth_signTypedData_v4). The signature is checked here before it is pooled.
  const attesters = [
    ...list(process.env.SPINBRIDGE_ATTESTER_PKS).map((k) => { const w = new Wallet(k); return { address: w.address, sign: (_dst, d, t, v) => w.signTypedData(d, t, v) }; }),
    ...list(process.env.SPINBRIDGE_ATTESTER_ACCOUNTS).map((a) => {
      const address = getAddress(a);
      return { address, sign: async (dst, d, t, v) => {
        const sig = await (await dst.provider.getSigner(address)).signTypedData(d, t, v);
        if (verifyTypedData(d, t, v, sig) !== address) throw new Error(`the node on ${dst.chainId} did not sign as ${address}`);
        return sig;
      } };
    }),
  ];
  // The relayer: SPINBRIDGE_RELAYER_PK (a key here) or SPINBRIDGE_RELAYER_ACCOUNT (the node signs, eth_sendTransaction).
  const relayerKey = process.env.SPINBRIDGE_RELAYER_PK;
  const relayerAccount = process.env.SPINBRIDGE_RELAYER_ACCOUNT ? getAddress(process.env.SPINBRIDGE_RELAYER_ACCOUNT) : null;
  const relayerSigner = relayerKey ? (dst) => new Wallet(relayerKey, dst.provider) : relayerAccount ? (dst) => dst.provider.getSigner(relayerAccount) : null;
  const doAttest = ROLE === 'attester' || ROLE === 'both';
  const doRelay = ROLE === 'relayer' || ROLE === 'both';

  log(`SPINBRIDGE relayer role=${ROLE} mode=${LIVE ? 'LIVE' : 'DRY-RUN'} chains=${[...chains.keys()].join(',')} threshold=${cfg.threshold} attesters=${attesters.length}`);
  if (doAttest && attesters.length === 0) log('WARN: attester role with no SPINBRIDGE_ATTESTER_PKS or SPINBRIDGE_ATTESTER_ACCOUNTS — will only observe');
  if (doRelay && LIVE && !relayerSigner) throw new Error('--live relayer needs SPINBRIDGE_RELAYER_PK or SPINBRIDGE_RELAYER_ACCOUNT');

  for (;;) {
    try {
      if (doAttest) await attestPass(cfg, st, chains, attesters);
      if (doRelay) await relayPass(cfg, st, chains, relayerSigner);
      saveState(cfg, st);
    } catch (e) {
      log('pass error:', e.message || e);
      if (ONCE) process.exit(1);
    }
    if (ONCE) break;
    await new Promise((r) => setTimeout(r, cfg.pollIntervalMs || 2000));
  }
}

/** ATTESTER: scan Sent events on every chain, sign for the destination, pool; then re-attest anything
 *  pooled but undelivered whose destination epoch moved or that still lacks our signature(s). */
async function attestPass(cfg, st, chains, attesters) {
  // 1. scan new Sent events
  for (const src of chains.values()) {
    const head = await src.provider.getBlockNumber();
    const last = st.cursors[src.chainId] ?? ((src.fromBlock ?? 0) - 1);
    const cur = nextCursor(last, head, cfg.confirmations);
    if (!cur.hasWork) continue;
    // in windows the rpc will answer (FINDINGS: public endpoints cap eth_getLogs); the window that works is kept
    const scan = await scanLogs((f, t) => src.bridge.queryFilter(src.bridge.filters.Sent(), f, t), cur.from, cur.to, {
      range: src.logRange ?? src.maxLogRange,
      onShrink: (r, why) => log(`getLogs on ${src.chainId}: window refused (${why}); now ${r} blocks`),
    });
    src.logRange = scan.range;
    if (!scan.done) log(`getLogs on ${src.chainId}: caught up to block ${scan.scannedTo} of ${cur.to}; the rest next pass`);
    const logs = scan.logs;
    for (const ev of logs) {
      const raw = ev.args.message;
      const m = normalizeMessage({
        srcChainId: raw[0], srcBridge: raw[1], dstChainId: raw[2], dstBridge: raw[3], srcToken: raw[4],
        dstToken: raw[5], sender: raw[6], recipient: raw[7], amount: raw[8], nonce: raw[9], payloadHash: raw[10],
      });
      const opId = opIdOf(m.srcChainId, m.srcBridge, m.nonce);
      if (opId !== ev.args.opId) { log(`!! opId mismatch for event ${ev.transactionHash} — skipping`); continue; }
      if (!chains.has(Number(m.dstChainId))) { log(`skip ${opId.slice(0, 10)}: destination ${m.dstChainId} not configured`); continue; }
      if (!st.attestations[opId]) {
        st.attestations[opId] = { message: messageToJson(m), srcTx: ev.transactionHash, srcChainId: Number(m.srcChainId), dstChainId: Number(m.dstChainId), epoch: null, sigs: {} };
      }
    }
    st.cursors[src.chainId] = scan.scannedTo;
  }
  // 2. (re)attest every pooled, undelivered message under the destination's CURRENT epoch
  const epochByChain = new Map();
  for (const [opId, pool] of Object.entries(st.attestations)) {
    if (st.delivered[opId] || pool.deliveredSeen) continue;
    const dst = chains.get(pool.dstChainId);
    if (!dst) continue;
    const m = normalizeMessage(pool.message);
    if (!epochByChain.has(dst.chainId)) epochByChain.set(dst.chainId, Number(await dst.bridge.attesterEpoch()));
    const epoch = epochByChain.get(dst.chainId);
    if (pool.epoch !== null && pool.epoch !== epoch) { log(`epoch on ${dst.chainId} moved ${pool.epoch}->${epoch}: re-attesting ${opId.slice(0, 10)}`); pool.sigs = {}; }
    if (pool.epoch !== epoch) pool.epoch = epoch;
    const need = attesters.filter((w) => !pool.sigs[w.address]);
    if (need.length === 0) continue;
    // Would the destination accept it? (same checks deliver() makes; attesters never sign a message the peer/route model rejects)
    const [peer, route, already] = await Promise.all([dst.bridge.peers(m.srcChainId), dst.bridge.routes(m.dstToken, m.srcChainId), dst.bridge.delivered(opId)]);
    if (already) { pool.deliveredSeen = true; continue; }
    if (getAddress(peer) !== m.srcBridge) { log(`skip ${opId.slice(0, 10)}: dst peer[${m.srcChainId}]=${peer} != srcBridge`); continue; }
    if (getAddress(route) !== m.srcToken) { log(`skip ${opId.slice(0, 10)}: dst route[${m.dstToken}][${m.srcChainId}]=${route} != srcToken`); continue; }
    if (getAddress(dst.bridge.target) !== m.dstBridge) { log(`skip ${opId.slice(0, 10)}: dstBridge != configured bridge on ${m.dstChainId}`); continue; }
    const domain = domainFor(m.dstChainId, m.dstBridge);
    const value = typedValue(m, epoch);
    const expect = await dst.bridge.hashMessage(m, epoch);
    const local = digest(m, epoch, m.dstChainId, m.dstBridge);
    if (expect !== local) throw new Error(`digest mismatch vs destination for ${opId}: local ${local} chain ${expect}`);
    for (const w of need) {
      const isA = await dst.bridge.isAttester(w.address);
      if (!isA) { log(`  ${w.address.slice(0, 10)} is not an attester on ${m.dstChainId} (epoch ${epoch}) — not signing ${opId.slice(0, 10)}`); continue; }
      pool.sigs[w.address] = await w.sign(dst, domain, TYPES, value);
      log(`attested ${opId.slice(0, 10)} ${m.srcChainId}->${m.dstChainId} amount=${m.amount} epoch=${epoch} by ${w.address.slice(0, 10)} (${Object.keys(pool.sigs).length}/${cfg.threshold})`);
    }
  }
}

/** RELAYER: deliver every pooled opId that has a quorum under the destination's current epoch. */
async function relayPass(cfg, st, chains, relayerSigner) {
  const petrol = cfg.petrolstation ? await petrolLatest(cfg.petrolstation) : null;
  if (cfg.petrolstation) {
    if (!petrol) log(`petrolstation unreachable (${cfg.petrolstation}): delivering without gas data this pass`);
    else log('gas ' + cfg.chains.map((c) => { const g = gasGate(petrol, c.chainId, c.maxGasGwei); return `${c.chainId}:${g.gasGwei ?? '?'}gwei/${g.blockTimeS ?? '?'}s${c.maxGasGwei !== undefined ? `≤${c.maxGasGwei}` : ''}`; }).join(' '));
  }
  for (const [opId, pool] of Object.entries(st.attestations)) {
    if (st.delivered[opId]) continue;
    const dst = chains.get(pool.dstChainId);
    if (!dst) continue;
    const m = normalizeMessage(pool.message);
    const [delivered, paused, peer, route, epoch, threshold, attesterList] = await Promise.all([
      dst.bridge.delivered(opId), dst.bridge.paused(), dst.bridge.peers(m.srcChainId), dst.bridge.routes(m.dstToken, m.srcChainId),
      dst.bridge.attesterEpoch(), dst.bridge.threshold(), dst.bridge.attesters(),
    ]);
    let mintCurrentLimit;
    try { mintCurrentLimit = await new Contract(m.dstToken, XERC20_ABI, dst.provider).mintingCurrentLimitOf(dst.bridge.target); } catch { /* not an xERC20 view? leave undefined */ }
    const plan = planDeliver(pool, {
      chainId: dst.chainId, bridge: dst.bridge.target, delivered, paused, peer, route, epoch, threshold,
      attesters: new Set(attesterList.map(getAddress)), mintCurrentLimit,
    });
    if (plan.act === 'skip') {
      if (plan.reason === 'already-delivered') { st.delivered[opId] = { at: 'seen' }; if (st.pending) delete st.pending[opId]; }
      log(`${plan.act} ${opId.slice(0, 10)}: ${plan.reason}`);
      continue;
    }
    if (plan.act === 'wait') { log(`wait ${opId.slice(0, 10)}: ${plan.reason}`); continue; }
    // preflight exactly what we would send
    try {
      await dst.bridge.deliver.staticCall(plan.message, plan.sigs);
    } catch (e) {
      log(`preflight FAILED ${opId.slice(0, 10)}: ${e.shortMessage || e.message}`);
      continue;
    }
    const capOf = (cfg.chains.find((c) => c.chainId === dst.chainId) || {}).maxGasGwei;
    const gas = gasGate(petrol, dst.chainId, capOf);
    if (gas.act === 'wait') { log(`wait ${opId.slice(0, 10)}: ${gas.reason} on ${dst.chainId} (petrolstation)`); continue; }
    if (!LIVE) { log(`DRY-RUN would deliver ${opId.slice(0, 10)} on ${dst.chainId} with ${plan.sigs.length} sigs [${plan.signers.map((s) => s.slice(0, 8)).join(',')}]`); continue; }
    const signer = await relayerSigner(dst);
    // a delivery that lands: replaced at +15% while not mined (never past maxGasGwei); one left pending resumes next pass
    st.pending = st.pending || {};
    const data = dst.bridge.interface.encodeFunctionData('deliver', [plan.message, plan.sigs]);
    const r = await sendUntilMined(signer, { to: dst.bridge.target, data }, {
      blockTimeS: gas.blockTimeS, maxGasGwei: capOf, resume: st.pending[opId], log: (m) => log(`  ${opId.slice(0, 10)}: ${m}`),
    });
    if (r.mined) {
      delete st.pending[opId];
      if (r.status !== 1) { log(`delivery REVERTED ${opId.slice(0, 10)} on ${dst.chainId} tx=${r.hash}`); continue; }
      st.delivered[opId] = { chainId: dst.chainId, tx: r.hash, block: r.blockNumber, replacements: r.replacements };
      log(`DELIVERED ${opId.slice(0, 10)} on ${dst.chainId} tx=${r.hash}${r.replacements ? ` after ${r.replacements} replacement(s)` : ''}`);
    } else if (r.consumed) {
      delete st.pending[opId];
      log(`nonce consumed elsewhere for ${opId.slice(0, 10)}: re-checking next pass`);
    } else {
      st.pending[opId] = r.pending;
      log(`PENDING ${opId.slice(0, 10)} on ${dst.chainId}: nonce ${r.pending.nonce}, ${r.pending.hashes.length} version(s) — resumes next pass`);
    }
  }
}

/** The petrolstation's latest.json, or null (never throws: missing gas data never stops the relayer). */
async function petrolLatest(url) {
  try {
    const r = await fetch(url, { signal: AbortSignal.timeout(5000) });
    return r.ok ? await r.json() : null;
  } catch { return null; }
}

main().catch((e) => { console.error(e); process.exit(1); });
