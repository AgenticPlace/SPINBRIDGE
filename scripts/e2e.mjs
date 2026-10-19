#!/usr/bin/env node
/*
 * e2e.mjs — the SPINBRIDGE end-to-end proof on two anvil chains (run via e2e-anvil.sh, which starts
 * the chains, runs the forge deploy script on both, then calls this).
 *
 * Proves, against real RPCs and the real relayer process:
 *   1. same factory/token/bridge address on both chains, different EIP-712 domains
 *   2. sendCanonical A→B (lock SCIEN·TIFIC-shaped mock → xSCI burn) → attest → deliver → mint on B
 *   3. replay refused; 1-sig refused; wrong-domain sigs refused; over-limit send refused
 *   4. B→A round trip and lockbox.withdraw releases the canonical
 *   5. attester rotation (epoch bump): stale pooled sigs are void; re-attest delivers the SAME opId
 * Exit non-zero on any failure. Prints a PASS/FAIL table.
 */
import { readFileSync, writeFileSync, existsSync, rmSync } from 'fs';
import { spawnSync } from 'child_process';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { JsonRpcProvider, Wallet, Contract, getAddress } from '../relayer/ethers.mjs';
import { TYPES, domainFor, typedValue, opIdOf, normalizeMessage } from '../relayer/relay-logic.mjs';
import { BRIDGE_ABI as SDK_BRIDGE_ABI, XERC20_ABI as SDK_XERC20_ABI, LOCKBOX_ABI as SDK_LOCKBOX_ABI, ERC20_ABI as SDK_ERC20_ABI } from '../sdk/js/abi.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const RPC_A = process.env.RPC_A || 'http://127.0.0.1:8545';
const RPC_B = process.env.RPC_B || 'http://127.0.0.1:8546';
const CHAIN_A = Number(process.env.CHAIN_A || 31337);
const CHAIN_B = Number(process.env.CHAIN_B || 31338);
const WORK = resolve(HERE, '.e2e');

// anvil default keys
const K = [
  '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80', // 0 deployer/owner
  '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d', // 1 alice
  '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a', // 2 bob
  '0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6', // 3 relayer
  '0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a', // 4
  '0x8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba', // 5 attester
  '0x92db14e403b83dfe3df233f83dfa3a0d7096f21ca9b0d6d6b8d88b2b4ec1564e', // 6 attester
  '0x4bbbf85ce3377467afe5d46f804f221813b2bb87f24d81f60f1fcdbf7cbf4356', // 7 attester
];

const BRIDGE_ABI = SDK_BRIDGE_ABI, ERC20_ABI = SDK_ERC20_ABI, XERC20_ABI = SDK_XERC20_ABI, LOCKBOX_ABI = SDK_LOCKBOX_ABI;

// every bridge send goes out with +25 % over its estimate: SpinXERC20's rate limits store block.timestamp, so a bare
// estimate can fall short by a few hundred gas when the block lands a second later (relayer/relay-logic GAS_HEADROOM_BPS)
const sendWithHeadroom = async (contract, method, ...args) =>
  contract[method](...args, { gasLimit: ((await contract[method].estimateGas(...args)) * 12_500n + 9_999n) / 10_000n });
const results = [];
const check = (name, cond, detail = '') => { results.push({ name, ok: !!cond, detail }); console.log(`${cond ? 'PASS' : 'FAIL'}  ${name}${detail ? '  — ' + detail : ''}`); };
const revertsWith = async (p, needle) => { try { await p; return false; } catch (e) { const s = [e.shortMessage, e.message, e.reason, e.revert && e.revert.name, e.data].filter(Boolean).join(' '); if (needle && !s.includes(needle)) console.log(`   (revert did not name ${needle}: ${s.slice(0, 160)})`); return needle ? s.includes(needle) : true; } };

async function main() {
  const dA = JSON.parse(readFileSync(resolve(ROOT, `contracts/deployments/${CHAIN_A}.json`), 'utf8'));
  const dB = JSON.parse(readFileSync(resolve(ROOT, `contracts/deployments/${CHAIN_B}.json`), 'utf8'));
  const DEC = Number(dA.tokenDecimals ?? 18);            // 18 for xSCI, 12 for the xwAR family
  const U = (x) => ethers.parseUnits(String(x), DEC);    // whole tokens → base units at the family's decimals
  console.log(`asset ${dA.tokenSymbol} (${DEC} dec) canonical ${dA.canonical}`);
  const pA = new JsonRpcProvider(RPC_A, CHAIN_A, { staticNetwork: true, cacheTimeout: -1 });
  const pB = new JsonRpcProvider(RPC_B, CHAIN_B, { staticNetwork: true, cacheTimeout: -1 });
  const owner = { a: new Wallet(K[0], pA), b: new Wallet(K[0], pB) };
  const alice = { a: new Wallet(K[1], pA), b: new Wallet(K[1], pB) };
  const bob = { a: new Wallet(K[2], pA), b: new Wallet(K[2], pB) };
  const attesterWallets = [K[5], K[6], K[7]].map((k) => new Wallet(k));

  const bridgeA = new Contract(dA.bridge, BRIDGE_ABI, pA), bridgeB = new Contract(dB.bridge, BRIDGE_ABI, pB);
  const tokenA = new Contract(dA.token, XERC20_ABI, pA), tokenB = new Contract(dB.token, XERC20_ABI, pB);
  const canon = new Contract(dA.canonical, ERC20_ABI, pA);
  const lockbox = new Contract(dA.lockbox, LOCKBOX_ABI, pA);

  // ── 1. same addresses, different domains ──
  check('factory address identical on A and B', dA.factory === dB.factory, dA.factory);
  check('token address identical on A and B', dA.token === dB.token, dA.token);
  check('bridge address identical on A and B', dA.bridge === dB.bridge, dA.bridge);
  const [dsA, dsB] = await Promise.all([bridgeA.DOMAIN_SEPARATOR(), bridgeB.DOMAIN_SEPARATOR()]);
  check('EIP-712 domain separators differ per chain', dsA !== dsB);
  check('peers wired both ways', getAddress(await bridgeA.peers(CHAIN_B)) === getAddress(dB.bridge) && getAddress(await bridgeB.peers(CHAIN_A)) === getAddress(dA.bridge));
  check('routes wired both ways', getAddress(await bridgeA.routes(dA.token, CHAIN_B)) === getAddress(dB.token) && getAddress(await bridgeB.routes(dB.token, CHAIN_A)) === getAddress(dA.token));
  check('lockbox registered on A (canonical chain)', getAddress(await bridgeA.lockboxOf(dA.token)) === getAddress(dA.lockbox));

  // relayer config from deployments
  const cfgPath = resolve(WORK, 'config.json');
  const statePath = resolve(WORK, 'state.json');
  if (existsSync(statePath)) rmSync(statePath);
  writeFileSync(cfgPath, JSON.stringify({
    threshold: Number(dB.threshold), pollIntervalMs: 500, confirmations: 0, stateFile: './state.json',
    chains: [
      { chainId: CHAIN_A, name: 'anvil-a', rpc: RPC_A, bridge: dA.bridge, fromBlock: Number(process.env.FROM_A || 0) }, // a fork starts at its fork block
      { chainId: CHAIN_B, name: 'anvil-b', rpc: RPC_B, bridge: dB.bridge, fromBlock: Number(process.env.FROM_B || 0) },
    ],
  }, null, 2));
  const runRelayer = (extra = []) => spawnSync(process.execPath, [resolve(ROOT, 'relayer/relayer.mjs'), '--once', '--role', 'both', ...extra], {
    env: { ...process.env, CONFIG: cfgPath, SPINBRIDGE_ATTESTER_PKS: [K[5], K[6], K[7]].join(','), SPINBRIDGE_RELAYER_PK: K[3] },
    encoding: 'utf8',
  });
  // A real relayer loops; `--once` is one pass. Run up to `tries` passes until `pred()` holds (each pass is
  // idempotent), so a slow runner cannot turn "not yet delivered" into a false negative.
  const relayUntil = async (pred, tries = 4, extra = ['--live']) => {
    let last = null;
    for (let i = 0; i < tries; i++) {
      last = runRelayer(extra);
      if (last.status === 0 && (await pred())) return { ok: true, run: last, tries: i + 1 };
      await new Promise((r) => setTimeout(r, 750));
    }
    console.log('   relayer output (last pass):\n' + ((last && (last.stdout + last.stderr)) || '').split('\n').slice(-25).join('\n'));
    return { ok: false, run: last, tries };
  };

  // ── 2. sendCanonical A→B ──
  const AMT = U('100');
  const canonBefore = await canon.balanceOf(alice.a.address);
  await (await canon.connect(alice.a).approve(dA.bridge, AMT)).wait();
  const nonce0 = await bridgeA.outboundNonce();
  const tx1 = await sendWithHeadroom(bridgeA.connect(alice.a), 'sendCanonical', dA.token, AMT, CHAIN_B, bob.b.address);
  const rc1 = await tx1.wait();
  const sent1 = rc1.logs.map((l) => { try { return bridgeA.interface.parseLog(l); } catch { return null; } }).find((l) => l && l.name === 'Sent');
  const opId1 = sent1.args.opId;
  check('sendCanonical emitted Sent with expected opId', opId1 === opIdOf(CHAIN_A, dA.bridge, nonce0));
  check('canonical locked in lockbox', (await canon.balanceOf(dA.lockbox)) === AMT);
  check('no xSCI stranded on bridge A', (await tokenA.balanceOf(dA.bridge)) === 0n);
  check('no standing canonical allowance bridge→lockbox', (await canon.allowance(dA.bridge, dA.lockbox)) === 0n);

  // dry-run first: must NOT deliver
  const dry = runRelayer(); // no --live
  check('relayer dry-run does not deliver', dry.status === 0 && /DRY-RUN would deliver/.test(dry.stdout) && !(await bridgeB.delivered(opId1)), dry.status !== 0 ? dry.stderr.slice(-300) : '');
  const live = await relayUntil(() => bridgeB.delivered(opId1));
  check('relayer --live delivers A→B', live.ok, `${live.tries} pass(es)`);
  check('bob received 100 xSCI on B', (await tokenB.balanceOf(bob.b.address)) === AMT);
  check('B mint limit consumed by exactly 100', (await tokenB.mintingCurrentLimitOf(dB.bridge)) === BigInt(dB.mintLimit) - AMT);
  const m1 = normalizeMessage({ srcChainId: CHAIN_A, srcBridge: dA.bridge, dstChainId: CHAIN_B, dstBridge: dB.bridge, srcToken: dA.token, dstToken: dB.token, sender: alice.a.address, recipient: bob.b.address, amount: AMT, nonce: nonce0, payloadHash: ethers.ZeroHash });
  const epochB = await bridgeB.attesterEpoch();
  const domB = domainFor(CHAIN_B, dB.bridge);
  const sigsB = await Promise.all(attesterWallets.map((w) => w.signTypedData(domB, TYPES, typedValue(m1, epochB))));
  const sortedB = attesterWallets.map((w, i) => ({ a: w.address, s: sigsB[i] })).sort((x, y) => (BigInt(x.a) < BigInt(y.a) ? -1 : 1));
  check('hashMessage on B == local digest', (await bridgeB.hashMessage(m1, epochB)) === ethers.TypedDataEncoder.hash(domB, TYPES, typedValue(m1, epochB)));

  // ── 3. negatives ──
  check('replay refused (AlreadyDelivered)', await revertsWith(bridgeB.deliver.staticCall(m1, sortedB.slice(0, 2).map((x) => x.s)), 'AlreadyDelivered'));
  // a fresh message (send 1 xSCI back... no — make a fresh A→B send by alice with plain send)
  await (await tokenA.connect(alice.a).approve(dA.bridge, U('1000'))).wait();
  // alice needs xSCI on A: deposit via lockbox? use sendCanonical again for bob, but capture message and DON'T relay yet
  await (await canon.connect(alice.a).approve(dA.bridge, U('5'))).wait();
  const nonce1 = await bridgeA.outboundNonce();
  await (await sendWithHeadroom(bridgeA.connect(alice.a), 'sendCanonical', dA.token, U('5'), CHAIN_B, bob.b.address)).wait();
  const m2 = normalizeMessage({ ...m1, amount: U('5'), nonce: nonce1 });
  const sigs2 = (await Promise.all(attesterWallets.map(async (w) => ({ a: w.address, s: await w.signTypedData(domB, TYPES, typedValue(m2, epochB)) })))).sort((x, y) => (BigInt(x.a) < BigInt(y.a) ? -1 : 1));
  check('1 signature refused (InsufficientSignatures)', await revertsWith(bridgeB.deliver.staticCall(m2, [sigs2[0].s]), 'InsufficientSignatures'));
  const domA = domainFor(CHAIN_A, dA.bridge);
  const wrongDom = (await Promise.all(attesterWallets.map(async (w) => ({ a: w.address, s: await w.signTypedData(domA, TYPES, typedValue(m2, epochB)) })))).sort((x, y) => (BigInt(x.a) < BigInt(y.a) ? -1 : 1));
  check('signatures under chain A domain refused on B', await revertsWith(bridgeB.deliver.staticCall(m2, wrongDom.slice(0, 2).map((x) => x.s))));
  await (await canon.connect(alice.a).approve(dA.bridge, BigInt(dA.burnLimit) + 1n)).wait();
  check('over-limit send refused (burn limit)', await revertsWith(bridgeA.connect(alice.a).sendCanonical.staticCall(dA.token, BigInt(dA.burnLimit) + 1n, CHAIN_B, bob.b.address), 'IXERC20_NotHighEnoughLimits'));
  await (await canon.connect(alice.a).approve(dA.bridge, 0n)).wait();
  // deliver m2 properly via relayer so bob has 105
  const live2 = await relayUntil(() => bridgeB.delivered(opIdOf(CHAIN_A, dA.bridge, nonce1)));
  check('relayer delivers second message', live2.ok, `${live2.tries} pass(es)`);

  // ── 4. round trip B→A + lockbox.withdraw ──
  await (await tokenB.connect(bob.b).approve(dB.bridge, U('40'))).wait();
  const nonceB0 = await bridgeB.outboundNonce();
  await (await sendWithHeadroom(bridgeB.connect(bob.b), 'send', dB.token, U('40'), CHAIN_A, alice.a.address)).wait();
  const opBack = opIdOf(CHAIN_B, dB.bridge, nonceB0);
  const live3 = await relayUntil(() => bridgeA.delivered(opBack));
  check('relayer delivers B→A round trip', live3.ok, `${live3.tries} pass(es)`);
  check('alice has 40 xSCI on A', (await tokenA.balanceOf(alice.a.address)) === U('40'));
  await (await tokenA.connect(alice.a).approve(dA.lockbox, U('40'))).wait();
  await (await lockbox.connect(alice.a).withdraw(U('40'))).wait();
  check('lockbox.withdraw returns canonical 1:1', (await canon.balanceOf(alice.a.address)) === canonBefore - U('105') + U('40'));
  check('lockbox holds exactly what is still bridged out (65)', (await canon.balanceOf(dA.lockbox)) === U('65'));

  // ── 4b. payload: a swap-on-arrival order's hash travels inside the signed message ──
  const H = ethers.keccak256(ethers.toUtf8Bytes('spinarrival-order:e2e'));
  await (await canon.connect(alice.a).approve(dA.bridge, U('2'))).wait();
  const nonceP = await bridgeA.outboundNonce();
  const rcP = await (await sendWithHeadroom(bridgeA.connect(alice.a), 'sendCanonicalWithPayload', dA.token, U('2'), CHAIN_B, bob.b.address, H)).wait();
  const sentP = rcP.logs.map((l) => { try { return bridgeA.interface.parseLog(l); } catch { return null; } }).find((l) => l && l.name === 'Sent');
  check('sendCanonicalWithPayload: Sent carries the payloadHash', sentP && sentP.args.message[10] === H);
  const mP = normalizeMessage({ ...m1, amount: U('2'), nonce: nonceP, payloadHash: H });
  const stripped = (await Promise.all(attesterWallets.map(async (w) => ({ a: w.address, s: await w.signTypedData(domB, TYPES, typedValue({ ...mP, payloadHash: ethers.ZeroHash }, epochB)) })))).sort((x, y) => (BigInt(x.a) < BigInt(y.a) ? -1 : 1));
  check('sigs over a stripped payloadHash refused', await revertsWith(bridgeB.deliver.staticCall(mP, stripped.slice(0, 2).map((x) => x.s))));
  const liveP = await relayUntil(() => bridgeB.delivered(opIdOf(CHAIN_A, dA.bridge, nonceP)));
  check('relayer delivers the payload message (hash attested end to end)', liveP.ok, `${liveP.tries} pass(es)`);
  check('no bridge fee: the whole amount arrives (bob 65+2 = 67)', (await tokenB.balanceOf(bob.b.address)) === U('67'));

  // ── 5. attester rotation ──
  await (await canon.connect(alice.a).approve(dA.bridge, U('1'))).wait();
  const nonce3 = await bridgeA.outboundNonce();
  await (await sendWithHeadroom(bridgeA.connect(alice.a), 'sendCanonical', dA.token, U('1'), CHAIN_B, bob.b.address)).wait();
  const op3 = opIdOf(CHAIN_A, dA.bridge, nonce3);
  runRelayer(); // attester pools sigs under epoch 1 (dry-run: not delivered)
  const st = JSON.parse(readFileSync(statePath, 'utf8'));
  check('attestations pooled under epoch 1', st.attestations[op3] && st.attestations[op3].epoch === Number(epochB) && Object.keys(st.attestations[op3].sigs).length === 3);
  // rotate: keep attesters 6,7 + add key 4 ; threshold 2 → epoch 2 ; key 5 is OUT
  const newSet = [new Wallet(K[6]).address, new Wallet(K[7]).address, new Wallet(K[4]).address];
  await (await bridgeB.connect(owner.b).setAttesters(newSet, 2)).wait();
  check('epoch bumped to 2', (await bridgeB.attesterEpoch()) === epochB + 1n);
  const m3 = normalizeMessage({ ...m1, amount: U('1'), nonce: nonce3 });
  const stale = Object.entries(st.attestations[op3].sigs).sort((x, y) => (BigInt(x[0]) < BigInt(y[0]) ? -1 : 1)).map((e) => e[1]);
  check('stale epoch-1 sigs refused after rotation', await revertsWith(bridgeB.deliver.staticCall(m3, stale.slice(0, 2))));
  const live4 = await relayUntil(() => bridgeB.delivered(op3)); // key 5 no longer attester → 6,7 re-sign under epoch 2 → deliver
  check('re-attested under epoch 2 and delivered (same opId)', live4.ok, live4.ok && /re-attest/.test(live4.run.stdout) ? 're-attest observed' : `${live4.tries} pass(es)`);
  check('bob final balance 100+5-40+2+1 = 68 xSCI on B', (await tokenB.balanceOf(bob.b.address)) === U('68'));

  // ── summary ──
  const failed = results.filter((r) => !r.ok);
  console.log('\n' + '─'.repeat(72));
  console.log(`SPINBRIDGE e2e: ${results.length - failed.length}/${results.length} passed`);
  for (const r of results) console.log(`  ${r.ok ? 'PASS' : 'FAIL'}  ${r.name}`);
  writeFileSync(resolve(WORK, 'results.json'), JSON.stringify({ chainA: CHAIN_A, chainB: CHAIN_B, rpcA: RPC_A, rpcB: RPC_B, opId1, deployments: { a: dA, b: dB }, results }, null, 2));
  process.exit(failed.length ? 1 : 0);
}
main().catch((e) => { console.error('e2e crashed:', e); process.exit(2); });
