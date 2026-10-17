#!/usr/bin/env node
// sdk/js/selftest.mjs — pure tests for quote-logic + the pinned vectors. No RPC.
import { readFileSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { Interface } from '../../relayer/ethers.mjs';
import { BRIDGE_ABI, XERC20_ABI, LOCKBOX_ABI } from './abi.mjs';
import { quoteMath, etaSeconds, statusOf, REASONS } from './quote-logic.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const V = JSON.parse(readFileSync(resolve(HERE, '..', 'vectors.json'), 'utf8'));
let pass = 0, fail = 0;
const ok = (c, n) => { if (c) { pass++; console.log(`  ok   ${n}`); } else { fail++; console.log(`  FAIL ${n}`); } };
const eq = (a, b, n) => ok(a === b, `${n}${a === b ? '' : ` (got ${a}, want ${b})`}`);

console.log('vectors vs live ABI');
const iface = new Interface([...BRIDGE_ABI, ...XERC20_ABI, ...LOCKBOX_ABI]);
for (const [sig, sel] of Object.entries(V.selectors)) eq(iface.getFunction(sig).selector, sel, `selector ${sig}`);
eq(iface.getEvent('Sent').topicHash, V.topics.Sent, 'Sent topic');
eq(iface.getEvent('Delivered').topicHash, V.topics.Delivered, 'Delivered topic');
const parsed = new Interface(BRIDGE_ABI).parseLog({ topics: V.sentLog.topics, data: V.sentLog.data });
eq(parsed.name, 'Sent', 'Sent log decodes');
eq(parsed.args.opId, V.sentLog.opId, 'Sent opId');
eq(parsed.args.message[9].toString(), V.sentLog.message.nonce, 'Sent message nonce');
eq(parsed.args.message[10], V.sentLog.message.payloadHash, 'Sent message payloadHash');
ok(!iface.hasFunction?.('quoteFee') && !BRIDGE_ABI.some((f) => /quoteFee|feeBps|FEE_COLLECTOR/.test(f)), 'no fee functions in the ABI');
eq(V.sentLog.opId, '0xdc286b046ce8bfeb8085b52408c30c8b7ed5918e1b1c276b6172cdc4cf30252e', 'opId equals the forge/relayer vector');

console.log('quoteMath');
const B1 = '0x1111111111111111111111111111111111111111', T1 = '0x2222222222222222222222222222222222222222';
const base = { amount: 100n, srcPeer: B1, dstPeer: B1, srcBridge: B1, dstBridge: B1, srcRoute: T1, dstRoute: T1, srcToken: T1, srcPaused: false, dstPaused: false, srcBurnLimit: 1000n, dstMintLimit: 1000n };
let q = quoteMath(base);
ok(q.deliverable && q.reasons.length === 0 && q.net === 100n, 'happy → deliverable');
q = quoteMath({ ...base, fee: 3n, feeBps: 300 });
ok(q.net === 100n && !('fee' in q) && !('feeBps' in q), 'no bridge fee: net = amount (stale fee inputs ignored)');
eq(quoteMath({ ...base, amount: 0n }).reasons[0], REASONS.ZERO_AMOUNT, 'zero amount');
eq(quoteMath({ ...base, srcPeer: ethers.ZeroAddress }).reasons[0], REASONS.UNKNOWN_PEER, 'unknown peer');
eq(quoteMath({ ...base, dstPeer: '0x9999999999999999999999999999999999999999' }).reasons[0], REASONS.PEER_MISMATCH, 'peer mismatch (dst does not trust src)');
eq(quoteMath({ ...base, srcRoute: ethers.ZeroAddress }).reasons[0], REASONS.UNKNOWN_ROUTE, 'unknown route (src)');
eq(quoteMath({ ...base, dstRoute: '0x9999999999999999999999999999999999999999' }).reasons[0], REASONS.UNKNOWN_ROUTE, 'unknown route (dst side)');
eq(quoteMath({ ...base, srcPaused: true }).reasons[0], REASONS.SRC_PAUSED, 'src paused');
eq(quoteMath({ ...base, dstPaused: true }).reasons[0], REASONS.DST_PAUSED, 'dst paused');
eq(quoteMath({ ...base, srcBurnLimit: 50n }).reasons[0], REASONS.SRC_BURN_LIMIT, 'src burn limit');
eq(quoteMath({ ...base, dstMintLimit: 50n }).reasons[0], REASONS.DST_MINT_LIMIT, 'dst mint limit');
eq(quoteMath({ ...base, fee: 60n, srcBurnLimit: 50n }).reasons[0], REASONS.SRC_BURN_LIMIT, 'limits compare against the whole amount');
eq(quoteMath({ ...base, canonical: true, lockbox: ethers.ZeroAddress }).reasons[0], REASONS.NO_LOCKBOX, 'canonical without lockbox');
ok(quoteMath({ ...base, canonical: true, lockbox: B1 }).deliverable, 'canonical with lockbox');
console.log('eta / status');
eq(etaSeconds({ srcConfirmations: 2, srcBlockTime: 12, dstBlockTime: 2, pollSeconds: 2 }), 30, 'eta = conf·block + 2·poll + dstBlock');
eq(statusOf({ sent: false, delivered: false }), 'unknown', 'unknown');
eq(statusOf({ sent: true, delivered: false }), 'sent', 'sent');
eq(statusOf({ sent: true, delivered: false, attestations: 2, threshold: 2 }), 'attested', 'attested');
eq(statusOf({ sent: true, delivered: true }), 'delivered', 'delivered');
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
