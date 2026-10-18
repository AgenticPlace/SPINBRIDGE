/*
 * send.anvil.mjs — sendUntilMined against a real node: anvil with mining off, so a stuck delivery is what happens.
 * Local only. Usage: node send.anvil.mjs   (needs anvil on PATH)
 */
import { spawn } from 'child_process';
import { JsonRpcProvider, Wallet } from './ethers.mjs';
import { sendUntilMined } from './send.mjs';

const PORT = 8591;
const K = '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d'; // anvil dev key 1 (local only)
const TO = '0x000000000000000000000000000000000000dEaD';
let pass = 0, fail = 0;
const ok = (c, m, x = '') => { if (c) { pass++; console.log('  ok  ', m, x); } else { fail++; console.log('  FAIL', m, x); } };

const anvil = spawn('anvil', ['--port', String(PORT), '--no-mining', '--silent'], { stdio: 'ignore' });
const p = new JsonRpcProvider(`http://127.0.0.1:${PORT}`, 31337, { staticNetwork: true, cacheTimeout: -1 });
try {
  for (let i = 0; i < 50; i++) { try { await p.getBlockNumber(); break; } catch { await new Promise((r) => setTimeout(r, 200)); } }
  const w = new Wallet(K, p);
  const base = { windowMs: 800, pollMs: 100 };

  console.log('stuck, then a block: replaced, one version lands');
  setTimeout(() => p.send('evm_mine', []), 2200);
  const r1 = await sendUntilMined(w, { to: TO, data: '0x' }, { ...base, bumps: 4 });
  ok(r1.mined && r1.status === 1 && r1.replacements >= 2, 'mined after replacements', JSON.stringify({ rep: r1.replacements }));
  const blk = await p.getBlock('latest');
  ok(blk.transactions.length === 1 && blk.transactions[0] === r1.hash, 'exactly one version of the nonce in the block');

  console.log('a cap: the climb stops at maxGasGwei and the delivery stays pending');
  const fd = await p.getFeeData();
  const capGwei = Number(fd.maxFeePerGas) / 1e9 * 1.2; // room for one bump only
  const r2 = await sendUntilMined(w, { to: TO, data: '0x' }, { ...base, bumps: 5, maxGasGwei: capGwei });
  ok(!r2.mined && r2.pending && r2.pending.hashes.length <= 3, 'stays pending at the cap', `${r2.pending?.hashes.length} version(s)`);
  ok(BigInt(r2.pending.fees.maxFeePerGas) <= BigInt(Math.round(capGwei * 1e9)), 'never above the cap');

  console.log('the next pass resumes the same nonce instead of sending a second delivery');
  const nonceBefore = await p.getTransactionCount(w.address, 'pending');
  setTimeout(() => p.send('evm_mine', []), 400);
  const r3 = await sendUntilMined(w, { to: TO, data: '0x' }, { ...base, bumps: 1, maxGasGwei: capGwei, resume: r2.pending });
  ok(r3.mined && r2.pending.hashes.includes(r3.hash), 'the resumed delivery is one already sent');
  ok(nonceBefore === r2.pending.nonce + 1 && (await p.getTransactionCount(w.address, 'latest')) === r2.pending.nonce + 1, 'no second nonce was used');

  console.log('a healthy chain: mined at the first price');
  await p.send('evm_setAutomine', [true]);
  const r4 = await sendUntilMined(w, { to: TO, data: '0x' }, base);
  ok(r4.mined && r4.replacements === 0, 'no replacement');
} finally {
  anvil.kill();
}
console.log(`\nsend on anvil: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
