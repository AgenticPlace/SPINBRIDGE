#!/usr/bin/env node
// sdk/js/sdk.test.mjs — LIVE test of SpinBridgeClient against the two anvils that scripts/e2e-anvil.sh
// just deployed to (run by that script after e2e.mjs). Uses the deployments records + the relayer.
import { readFileSync, existsSync, rmSync, writeFileSync } from 'fs';
import { spawnSync } from 'child_process';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { Wallet } from '../../relayer/ethers.mjs';
import { SpinBridgeClient, REASONS } from './spinbridge.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..', '..');
const RPC_A = process.env.RPC_A || 'http://127.0.0.1:8545', RPC_B = process.env.RPC_B || 'http://127.0.0.1:8546';
const A = Number(process.env.CHAIN_A || 31337), B = Number(process.env.CHAIN_B || 31338);
const K = ['0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80', '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d', '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a', '0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6', null, '0x8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba', '0x92db14e403b83dfe3df233f83dfa3a0d7096f21ca9b0d6d6b8d88b2b4ec1564e', '0x4bbbf85ce3377467afe5d46f804f221813b2bb87f24d81f60f1fcdbf7cbf4356'];
const results = [];
const check = (n, c, d = '') => { results.push({ n, c }); console.log(`${c ? 'PASS' : 'FAIL'}  sdk-js: ${n}${d ? '  — ' + d : ''}`); };

const client = SpinBridgeClient.fromDeployments(resolve(ROOT, 'contracts/deployments'), { [A]: RPC_A, [B]: RPC_B });
const dA = JSON.parse(readFileSync(resolve(ROOT, `contracts/deployments/${A}.json`), 'utf8'));
const DEC = Number(dA.tokenDecimals ?? 18);
const U = (x) => ethers.parseUnits(String(x), DEC);
const sym = dA.tokenSymbol;
const alice = new Wallet(K[1]);
const bob = new Wallet(K[2]);

// quote canonical A→B
const q = await client.quote(A, B, sym, U('3'), { canonical: true });
check('quote canonical A→B deliverable', q.deliverable, q.reasons.join(','));
check('quote fee is 0 (no collector) and net == amount', q.fee === 0n && q.net === U('3'));
check('quote reports decimals + route', q.decimals === DEC && q.route.dstToken === client.chain(B).tokens[sym] && !!q.route.lockbox);
check('quote eta is a positive estimate', q.etaSeconds > 0);
// negatives
const qBad = await client.quote(A, B, '0x000000000000000000000000000000000000dEaD', U('1'));
check('unrouted token → unknown-route', qBad.reasons.includes(REASONS.UNKNOWN_ROUTE));
const qBig = await client.quote(A, B, sym, BigInt(dA.burnLimit) + 1n);
check('over burn limit → src-burn-limit', qBig.reasons.includes(REASONS.SRC_BURN_LIMIT));
// build unsigned
const plan = await client.buildSend(A, B, sym, U('3'), bob.address, alice.address, { canonical: true });
check('buildSend returns unsigned approve + send', plan.sendTx.to === client.chain(A).bridge.target && plan.sendTx.data.startsWith('0xa8996bde') && (plan.approveTx === null || plan.approveTx.data.startsWith('0x095ea7b3')));
// send with signer
const sent = await client.send(alice, A, B, sym, U('3'), bob.address, { canonical: true });
check('send() returns opId + parsed message', /^0x[0-9a-f]{64}$/.test(sent.opId) && sent.message.amount === U('3') && Number(sent.message.dstChainId) === B);
let st = await client.status(sent.opId, A);
check('status: sent, not delivered', st.state === 'sent' && st.sent && !st.delivered && st.deliverableNow);
// relay
const cfgPath = resolve(HERE, '..', '..', 'scripts', '.e2e', 'config.json');
const statePath = resolve(HERE, '..', '..', 'scripts', '.e2e', 'state.json');
const r = spawnSync(process.execPath, [resolve(ROOT, 'relayer/relayer.mjs'), '--once', '--role', 'both', '--live'], { env: { ...process.env, CONFIG: cfgPath, SPINBRIDGE_ATTESTER_PKS: [K[5], K[6], K[7]].join(','), SPINBRIDGE_RELAYER_PK: K[3] }, encoding: 'utf8' });
check('relayer pass ok', r.status === 0, r.status !== 0 ? (r.stderr || r.stdout).slice(-300) : '');
const client2 = new SpinBridgeClient({ [A]: { rpc: RPC_A, bridge: client.chain(A).bridge.target, tokens: client.chain(A).tokens }, [B]: { rpc: RPC_B, bridge: client.chain(B).bridge.target, tokens: client.chain(B).tokens } }, { attestationPool: statePath });
st = await client2.waitDelivered(sent.opId, A, { timeoutMs: 20_000, pollMs: 500 });
check('waitDelivered → delivered with tx', st.delivered && st.state === 'delivered' && !!st.deliveredTx);
check('status sees the attestation pool', st.attestations && st.attestations.count >= 2);
const failed = results.filter((x) => !x.c);
console.log(`sdk-js: ${results.length - failed.length}/${results.length} passed`);
process.exit(failed.length ? 1 : 0);
