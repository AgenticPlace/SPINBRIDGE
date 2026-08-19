#!/usr/bin/env node
// selftest.mjs — unit tests for relay-logic.mjs (pure). No RPC, no network. `node selftest.mjs`.
import { Wallet, verifyTypedData, getAddress } from './ethers.mjs';
import {
  TYPES, domainFor, digest, typedValue, messageTypehash, opIdOf, normalizeMessage, messageToJson,
  sortAndDedupSigs, selectQuorum, planDeliver, validateConfig, nextCursor,
} from './relay-logic.mjs';

let pass = 0, fail = 0;
const ok = (cond, name) => { if (cond) { pass++; console.log(`  ok   ${name}`); } else { fail++; console.log(`  FAIL ${name}`); } };
const eq = (a, b, name) => ok(a === b, `${name}${a === b ? '' : ` (got ${a}, want ${b})`}`);

// ── vectors pinned in contracts/test/SpinBridge.t.sol::test_digestVector_matchesRelayer ──
const B1 = '0x1111111111111111111111111111111111111111';
const VEC = {
  srcChainId: 31337, srcBridge: B1, dstChainId: 31338, dstBridge: B1,
  srcToken: '0x2222222222222222222222222222222222222222', dstToken: '0x2222222222222222222222222222222222222222',
  sender: '0x3333333333333333333333333333333333333333', recipient: '0x4444444444444444444444444444444444444444',
  amount: '1000000000000000000', nonce: 7,
};
console.log('vectors (must equal the forge test)');
eq(messageTypehash(), '0x7aeb9bd5f035a5848260128c6231c5dc248ef92f24b79724e1907ba9bf51411b', 'MESSAGE_TYPEHASH');
eq(digest(VEC, 1, 31338, B1), '0x61201ae5ee8e984b107085ac962d2c58a8c4696b396ff0dffabc1c6a0b157dd7', 'digest vector');
eq(opIdOf(31337, B1, 7), '0xdc286b046ce8bfeb8085b52408c30c8b7ed5918e1b1c276b6172cdc4cf30252e', 'opId vector');
ok(digest(VEC, 2, 31338, B1) !== digest(VEC, 1, 31338, B1), 'epoch changes the digest');
ok(digest(VEC, 1, 31337, B1) !== digest(VEC, 1, 31338, B1), 'chainId changes the digest (domain)');
ok(digest(VEC, 1, 31338, '0x2222222222222222222222222222222222222222') !== digest(VEC, 1, 31338, B1), 'bridge changes the digest (domain)');

console.log('normalize / json');
const m = normalizeMessage(VEC);
eq(typeof m.amount, 'bigint', 'amount is bigint');
eq(m.srcBridge, getAddress(B1), 'addresses checksummed');
eq(messageToJson(m).amount, '1000000000000000000', 'json round-trip amount');
let threw = false; try { normalizeMessage({ ...VEC, nonce: undefined }); } catch { threw = true; } ok(threw, 'missing field throws');

console.log('signing round trip');
const w1 = new Wallet('0x0000000000000000000000000000000000000000000000000000000000000001');
const w2 = new Wallet('0x0000000000000000000000000000000000000000000000000000000000000002');
const w3 = new Wallet('0x0000000000000000000000000000000000000000000000000000000000000003');
const dom = domainFor(31338, B1);
const s1 = await w1.signTypedData(dom, TYPES, typedValue(VEC, 1));
const s2 = await w2.signTypedData(dom, TYPES, typedValue(VEC, 1));
const s3 = await w3.signTypedData(dom, TYPES, typedValue(VEC, 1));
eq(verifyTypedData(dom, TYPES, typedValue(VEC, 1), s1), w1.address, 'sig1 recovers signer 1');
ok(verifyTypedData(dom, TYPES, typedValue(VEC, 2), s1) !== w1.address, 'sig under epoch 1 does not verify under epoch 2');

console.log('sort / dedup / quorum');
const sorted = sortAndDedupSigs([{ signer: w3.address, sig: s3 }, { signer: w1.address, sig: s1 }, { signer: w1.address, sig: 'dup' }, { signer: w2.address, sig: s2 }]);
eq(sorted.length, 3, 'dedup by signer');
ok(BigInt(sorted[0].signer) < BigInt(sorted[1].signer) && BigInt(sorted[1].signer) < BigInt(sorted[2].signer), 'ascending order');
const onlyTwo = sortAndDedupSigs([{ signer: w3.address, sig: s3 }, { signer: w1.address, sig: s1 }, { signer: w2.address, sig: s2 }], new Set([w1.address, w2.address]));
eq(onlyTwo.length, 2, 'non-attesters dropped');
eq(selectQuorum(sorted, 2).length, 2, 'quorum takes exactly threshold');
eq(selectQuorum(sorted, 4), null, 'quorum null when short');

console.log('planDeliver');
const pool = { message: VEC, epoch: 1, sigs: { [w1.address]: s1, [w2.address]: s2, [w3.address]: s3 } };
const ctx = { chainId: 31338, bridge: B1, delivered: false, paused: false, peer: B1, route: VEC.srcToken, epoch: 1, threshold: 2, attesters: new Set([w1.address, w2.address, w3.address]), mintCurrentLimit: 10n ** 20n };
let p = planDeliver(pool, ctx);
eq(p.act, 'deliver', 'happy → deliver'); eq(p.sigs.length, 2, 'exactly threshold sigs'); eq(p.opId, opIdOf(31337, B1, 7), 'opId');
eq(planDeliver(pool, { ...ctx, chainId: 31337 }).reason, 'wrong-destination-chain', 'wrong dst chain');
eq(planDeliver(pool, { ...ctx, bridge: '0x2222222222222222222222222222222222222222' }).reason, 'wrong-destination-bridge', 'wrong dst bridge');
eq(planDeliver(pool, { ...ctx, peer: '0x0000000000000000000000000000000000000000' }).reason, 'unknown-peer', 'no peer');
eq(planDeliver(pool, { ...ctx, peer: '0x9999999999999999999999999999999999999999' }).reason, 'unknown-peer', 'wrong peer');
eq(planDeliver(pool, { ...ctx, route: '0x9999999999999999999999999999999999999999' }).reason, 'unknown-route', 'wrong route');
eq(planDeliver({ ...pool, message: { ...VEC, amount: 0 } }, ctx).reason, 'zero-input', 'zero amount');
eq(planDeliver(pool, { ...ctx, delivered: true }).reason, 'already-delivered', 'delivered');
eq(planDeliver(pool, { ...ctx, paused: true }).act, 'wait', 'paused → wait');
ok(planDeliver(pool, { ...ctx, epoch: 2 }).reason.startsWith('epoch-mismatch'), 'epoch mismatch → wait');
ok(planDeliver(pool, { ...ctx, mintCurrentLimit: 1n }).reason.startsWith('mint-limit'), 'over mint limit → wait');
ok(planDeliver({ ...pool, sigs: { [w1.address]: s1 } }, ctx).reason.startsWith('insufficient-signatures'), 'insufficient → wait');
ok(planDeliver(pool, { ...ctx, attesters: new Set([w1.address]) }).reason.startsWith('insufficient-signatures'), 'non-attester sigs do not count');

console.log('config / cursor');
const good = { threshold: 2, pollIntervalMs: 1000, confirmations: 0, stateFile: './s.json', chains: [{ chainId: 1, rpc: 'http://a', bridge: B1 }, { chainId: 2, rpc: 'http://b', bridge: B1 }] };
eq(validateConfig(good).length, 0, 'good config');
ok(validateConfig({ ...good, chains: [good.chains[0], good.chains[0]] }).some((e) => /duplicate/.test(e)), 'duplicate chainId');
ok(validateConfig({ ...good, chains: [good.chains[0], { chainId: 2, rpc: 'ftp://x', bridge: B1 }] }).some((e) => /rpc/.test(e)), 'bad rpc');
ok(validateConfig({ ...good, chains: [good.chains[0], { chainId: 2, rpc: 'http://b', bridge: '0x12' }] }).some((e) => /bridge/.test(e)), 'bad bridge address');
ok(validateConfig({ ...good, threshold: 0 }).length > 0, 'threshold 0');
ok(validateConfig({ ...good, relayerKey: '0x..' }).some((e) => /keys/.test(e)), 'keys in config rejected');
const c = nextCursor(9, 20, 3);
ok(c.from === 10 && c.to === 17 && c.hasWork, 'cursor respects confirmations');
ok(!nextCursor(20, 20, 1).hasWork, 'no work at head');

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
