#!/usr/bin/env node
// selftest.mjs — unit tests for relay-logic.mjs (pure). No RPC, no network. `node selftest.mjs`.
import { Wallet, verifyTypedData, getAddress } from './ethers.mjs';
import {
  TYPES, domainFor, digest, typedValue, messageTypehash, opIdOf, normalizeMessage, messageToJson,
  sortAndDedupSigs, selectQuorum, planDeliver, validateConfig, nextCursor, gasGate, relayWindowMs, bumpFees, capFees, withHeadroom,
  scanLogs, DEFAULT_LOG_RANGE, validateConfig as _vc,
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
  amount: '1000000000000000000', nonce: 7, payloadHash: '0x' + '00'.repeat(32),
};
console.log('vectors (must equal the forge test)');
eq(messageTypehash(), '0x1d5ba03daf8c8d9306f9294e98bc318852719dff128c7f889c157f979554f2f1', 'MESSAGE_TYPEHASH');
eq(digest(VEC, 1, 31338, B1), '0x6e54fe52663e882bb9940e886e50f81452d12ea0bff3e09521fc46ccc2f427df', 'digest vector');
eq(opIdOf(31337, B1, 7), '0xdc286b046ce8bfeb8085b52408c30c8b7ed5918e1b1c276b6172cdc4cf30252e', 'opId vector');
ok(digest(VEC, 2, 31338, B1) !== digest(VEC, 1, 31338, B1), 'epoch changes the digest');
ok(digest(VEC, 1, 31337, B1) !== digest(VEC, 1, 31338, B1), 'chainId changes the digest (domain)');
ok(digest(VEC, 1, 31338, '0x2222222222222222222222222222222222222222') !== digest(VEC, 1, 31338, B1), 'bridge changes the digest (domain)');
ok(digest({ ...VEC, payloadHash: '0x' + 'ab'.repeat(32) }, 1, 31338, B1) !== digest(VEC, 1, 31338, B1), 'payloadHash changes the digest (a swap order is signed)');
eq(digest({ ...VEC, payloadHash: '0x' + 'ab'.repeat(32) }, 1, 31338, B1), '0x281354ed7e1c3c361c2ca18b2db5e6e39fdefbce6301f2a3558eb9fe95e0e14b', 'digest vector with a payload');

console.log('normalize / json');
const m = normalizeMessage(VEC);
eq(typeof m.amount, 'bigint', 'amount is bigint');
eq(m.srcBridge, getAddress(B1), 'addresses checksummed');
eq(messageToJson(m).amount, '1000000000000000000', 'json round-trip amount');
let threw = false; try { normalizeMessage({ ...VEC, nonce: undefined }); } catch { threw = true; } ok(threw, 'missing field throws');
let threwPayload = false; try { normalizeMessage({ ...VEC, payloadHash: '0x1234' }); } catch { threwPayload = true; } ok(threwPayload, 'a payloadHash that is not 32 bytes throws');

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

console.log('petrolstation gas gate');
const petrol = { chains: { '1': { block_time_s: 12, gas_age_s: 3, latest: { rpc: { gas_price: '45000000000' } } }, '8453': { block_time_s: 2, latest: { rpc: { gas_price: '6000000' } } } } };
eq(gasGate(petrol, 1, 30).act, 'wait', 'mainnet at 45 gwei over a 30 gwei cap → wait (stays pooled)');
eq(gasGate(petrol, 1, 50).act, 'go', 'under the cap → go');
eq(gasGate(petrol, 1, undefined).act, 'go', 'no cap → diagnostics only');
eq(gasGate(petrol, 8453, 1).gasGwei, 0.006, 'gwei from wei, small values exact');
eq(gasGate(petrol, 8453, 1).blockTimeS, 2, 'block time reported');
eq(gasGate(null, 1, 30).act, 'go', 'petrolstation down → never blocks');
eq(gasGate(petrol, 999, 30).act, 'go', 'uncovered chain → never blocks');
ok(validateConfig({ ...good, petrolstation: 'ftp://x' }).some((e) => /petrolstation/.test(e)), 'bad petrolstation url');
ok(validateConfig({ ...good, chains: [{ ...good.chains[0], maxGasGwei: -1 }, good.chains[1]] }).some((e) => /maxGasGwei/.test(e)), 'bad cap');
eq(validateConfig({ ...good, petrolstation: 'http://127.0.0.1:4029/petrolstation/latest.json', chains: [{ ...good.chains[0], maxGasGwei: 30 }, good.chains[1]] }).length, 0, 'petrolstation + cap accepted');

console.log('deliveries that land');
eq(relayWindowMs(12), 72_000, 'Ethereum: 6 blocks = 72 s');
eq(relayWindowMs(0.28), 10_000, 'Arbitrum: never under 10 s');
eq(relayWindowMs(null), 72_000, 'unknown block time → 12 s blocks');
{
  const b = bumpFees({ maxFeePerGas: 100n, maxPriorityFeePerGas: 10n });
  ok(b.maxFeePerGas === 115n && b.maxPriorityFeePerGas === 12n, 'bump +15% rounded up (≥ the 10–12.5% nodes want)');
  const c = capFees({ maxFeePerGas: 40n * 10n ** 9n, maxPriorityFeePerGas: 50n * 10n ** 9n }, 30);
  ok(c.capped && c.fees.maxFeePerGas === 30n * 10n ** 9n && c.fees.maxPriorityFeePerGas === 30n * 10n ** 9n, 'cap clamps the fee cap and the tip under it');
  ok(!capFees({ gasPrice: 1n }, undefined).capped, 'no cap → untouched');
}

{ // gas headroom: never the bare estimate (SpinXERC20 rate limits store block.timestamp)
  ok(withHeadroom(245_238n) === 306_548n, '+25 % over the estimate, rounded up');
  ok(withHeadroom(4n) === 5n && withHeadroom(1n) === 2n, 'never below the estimate');
}

{ // log scan: windows a public rpc will answer, nothing skipped (Base Sepolia's public rpc answers 200 blocks at most)
  const rpc = (cap, seen) => async (f, t) => {
    if (t - f + 1 > cap) throw new Error(`eth_getLogs is limited to a ${cap} range`);
    seen.push([f, t]);
    return [`${f}-${t}`];
  };
  let seen = [];
  let r = await scanLogs(rpc(200, seen), 1000, 1999, { range: 2000 });
  ok(r.done && r.scannedTo === 1999 && r.range === 200, 'a named cap is taken at its word (2000 → 200)');
  ok(seen.length === 5 && seen[0][0] === 1000 && seen[4][1] === 1999 && seen.every(([f, t], i) => i === 0 || f === seen[i - 1][1] + 1), 'windows are contiguous: no block skipped, none read twice');
  ok(r.logs.length === 5, 'every window\'s logs are returned');

  seen = [];
  const vague = async (f, t) => { if (t - f + 1 > 300) throw new Error('query returned more than 10000 results'); seen.push([f, t]); return []; };
  r = await scanLogs(vague, 0, 999, { range: 2000 });
  ok(r.done && r.range === 250 && r.scannedTo === 999, 'an unnamed cap is found by halving (1000 → 500 → 250)');

  seen = [];
  r = await scanLogs(rpc(200, seen), 0, 99_999, { range: 200, maxCalls: 10 });
  ok(!r.done && r.scannedTo === 1999 && seen.length === 10, 'a long gap is read in part: the cursor stops where reading stopped');
  const r2 = await scanLogs(rpc(200, seen), r.scannedTo + 1, 99_999, { range: r.range, maxCalls: 10 });
  ok(r2.scannedTo === 3999 && seen[10][0] === 2000, 'and the next pass resumes at the next block');

  let threw = false;
  try { await scanLogs(async () => { throw new Error('rpc down'); }, 0, 500, { range: 8 }); } catch { threw = true; }
  ok(threw, 'an rpc that refuses even the smallest window is an error, not an empty answer');
  r = await scanLogs(rpc(200, []), 50, 49, {});
  ok(r.done && r.scannedTo === 49 && r.logs.length === 0, 'nothing to read → nothing asked');
  ok(DEFAULT_LOG_RANGE === 2000, 'default window');
  const cfg = { threshold: 2, stateFile: './s.json', chains: [{ chainId: 1, rpc: 'http://a', bridge: '0x000000000000000000000000000000000000dEaD', maxLogRange: 0 }, { chainId: 2, rpc: 'http://b', bridge: '0x000000000000000000000000000000000000dEaD', maxLogRange: 200 }] };
  ok(_vc(cfg).length === 1 && /maxLogRange/.test(_vc(cfg)[0]), 'maxLogRange must be a positive integer');
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
