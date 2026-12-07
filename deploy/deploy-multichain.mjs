#!/usr/bin/env node
/*
 * deploy-multichain.mjs — SPINBRIDGE rail PREDICT / STATUS tool. It never signs and has no --live.
 *
 * For every leg in deploy/spinbridge-legs.json it:
 *   1. predicts the CREATE2 addresses (factory, bridge, token, lockbox) from the built artifacts in
 *      contracts/out + deploy/salts.json + the same inputs the forge script would use
 *      (OWNER, ATTESTERS, THRESHOLD, DEPLOYER, TOKEN_NAME/SYMBOL from env or --dry defaults),
 *   2. probes the chain (RPC reachable? Nick's CREATE2 deployer present? code at the predicted addresses?),
 *   3. writes the status back into spinbridge-legs.json (rpc_unreachable | no_factory | not-deployed | live)
 *      and prints a table.
 *
 * The signing path is contracts/script/DeploySpinBridge.s.sol — run it per chain with the SAME inputs;
 * this tool tells you, before and after, where the addresses will be / are.
 *
 *   node deploy/deploy-multichain.mjs                # probe every leg (tolerates unreachable RPCs)
 *   node deploy/deploy-multichain.mjs --offline      # predict only, no RPC
 *   node deploy/deploy-multichain.mjs --chains 1,32769
 *   node deploy/deploy-multichain.mjs --offline --asset xwar     # another asset family (same factory/bridge)
 *   node deploy/deploy-multichain.mjs --legs deploy/spinbridge-testnet-legs.json --plan   # testnets + owner commands
 *
 * --plan prints, per leg, the exact forge command the owner runs (keys: --ledger, or --private-key $NAME with
 * --key-env NAME; never a literal key), then the relayer config and the post-deploy steps. It still signs nothing.
 */
import { readFileSync, writeFileSync, existsSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { AbiCoder, keccak256, getAddress, id, JsonRpcProvider } from '../relayer/ethers.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const argv = process.argv.slice(2);
const flag = (f) => argv.includes(f);
const opt = (f, d) => { const i = argv.indexOf(f); return i >= 0 && argv[i + 1] ? argv[i + 1] : d; };
const OFFLINE = flag('--offline');
const ONLY = opt('--chains', '').split(',').map((s) => s.trim()).filter(Boolean);
const ASSET_ID = opt('--asset', 'xsci');
const CREATE2 = '0x4e59b44847b379578588920cA78FbF26c0B4956C';
const ZERO = '0x0000000000000000000000000000000000000000';

const legsPath = resolve(opt('--legs', resolve(HERE, 'spinbridge-legs.json')));
const PLAN = flag('--plan');
const KEY_ENV = opt('--key-env', '');
const salts = JSON.parse(readFileSync(resolve(HERE, 'salts.json'), 'utf8'));
const legs = JSON.parse(readFileSync(legsPath, 'utf8'));
const rpcMapPath = process.env.RPC_MAP || '/home/hacker/DeltaVerse/deploy/rpc-map.json';
const rpcMap = existsSync(rpcMapPath) ? JSON.parse(readFileSync(rpcMapPath, 'utf8')).chains : {};
/** A leg's RPCs: the legs file's own first, then the shared map's (an empty list in either never hides the other). */
const rpcsOf = (leg) => [...new Set([...(leg.rpc || []), ...(rpcMap[String(leg.chainId)]?.rpc || [])])];

// inputs that determine the initcode — MUST match what the forge script is run with
const SALT_TAG = process.env.SALT_TAG || legs.saltTag || salts.saltTag;
const OWNER = process.env.OWNER || '0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169';        // bankon.eth (OVERLORD) by default
const ATTESTERS = (process.env.ATTESTERS || '').split(',').map((s) => s.trim()).filter(Boolean);
const THRESHOLD = Number(process.env.THRESHOLD || 0);
const DEPLOYER = process.env.DEPLOYER || OWNER;                                             // broadcaster (token salt is bound to it)
const ASSET = (legs.assets || {})[ASSET_ID];
if (!ASSET) { console.error(`unknown asset family ${ASSET_ID}; known: ${Object.keys(legs.assets || {}).join(', ')}`); process.exit(2); }
const TOKEN_NAME = process.env.TOKEN_NAME || ASSET.tokenName;
const TOKEN_SYMBOL = process.env.TOKEN_SYMBOL || ASSET.tokenSymbol;
const TOKEN_DECIMALS = Number(process.env.TOKEN_DECIMALS || ASSET.decimals || 18);

function artifact(name) {
  const p = resolve(ROOT, `contracts/out/${name}.sol/${name}.json`);
  if (!existsSync(p)) throw new Error(`artifact missing: ${p} — run \`forge build\` in contracts/ first`);
  const a = JSON.parse(readFileSync(p, 'utf8'));
  return { bytecode: a.bytecode.object, abi: a.abi };
}
const salt = (suffix) => keccak256(ethers.concat([ethers.toUtf8Bytes(SALT_TAG), ethers.toUtf8Bytes(suffix)])); // keccak256(abi.encodePacked(string,string))
const create2 = (s, initCode, deployer = CREATE2) => ethers.getCreate2Address(deployer, s, keccak256(initCode));
const enc = (types, vals) => AbiCoder.defaultAbiCoder().encode(types, vals);

const F = artifact('SpinXERC20Factory');
const T = artifact('SpinXERC20');
const B = artifact('SpinBridge');
const L = artifact('SpinXERC20Lockbox');

const factoryAddr = create2(salt(salts.suffixes.factory), F.bytecode);
const tokenSalt = keccak256(ethers.concat([getAddress(DEPLOYER), salt(salts.suffixes.token), ethers.toUtf8Bytes(TOKEN_SYMBOL)])); // factory._tokenSalt
const tokenAddr = create2(tokenSalt, ethers.concat([T.bytecode, enc(['string', 'string', 'uint8', 'address'], [TOKEN_NAME, TOKEN_SYMBOL, TOKEN_DECIMALS, factoryAddr])]), factoryAddr);
const bridgeInputsKnown = ATTESTERS.length > 0 && THRESHOLD > 0;
const bridgeAddr = bridgeInputsKnown
  ? create2(salt(salts.suffixes.bridge), ethers.concat([B.bytecode, enc(['address', 'address[]', 'uint256'], [OWNER, ATTESTERS, THRESHOLD])]))
  : null;
const canonical = ASSET.canonical?.address || null; // null on testnets: the canonical leg deploys a mock (ASSET.canonical.deploy)
const lockboxAddr = canonical
  ? create2(keccak256(ethers.concat([salt(salts.suffixes.lockbox), tokenAddr, canonical])), ethers.concat([L.bytecode, enc(['address', 'address'], [tokenAddr, canonical])]), factoryAddr)
  : null;

console.log(`SPINBRIDGE rail — predict/status (never signs)`);
console.log(`  asset=${ASSET_ID} token=${TOKEN_SYMBOL} (${TOKEN_NAME}, ${TOKEN_DECIMALS} dec) canonical=${canonical ?? 'TBD'} saltTag=${SALT_TAG} owner=${OWNER} deployer=${DEPLOYER}`);
console.log(`  factory  ${factoryAddr}`);
console.log(`  token    ${tokenAddr}`);
console.log(`  bridge   ${bridgeAddr ?? '(set ATTESTERS + THRESHOLD to predict — they are constructor inputs)'}`);
console.log(`  lockbox  ${lockboxAddr ?? '(canonical address TBD)'}  (canonical leg only)`);
console.log('');

async function probe(leg) {
  const rec = { ...leg, predicted: { factory: factoryAddr, token: tokenAddr, bridge: bridgeAddr, lockbox: /canonical/.test(leg.role) ? lockboxAddr : null } };
  if (OFFLINE) { rec.status = leg.status === 'live' ? 'live' : 'not-deployed'; rec.probe = 'offline'; return rec; }
  const rpcs = rpcsOf(leg).slice(0, 3);
  if (!rpcs.length) { rec.status = 'rpc_unreachable'; rec.probe = 'no rpc known'; return rec; }
  for (const rpc of rpcs) {
    try {
      const p = new JsonRpcProvider(rpc, leg.chainId, { staticNetwork: true, cacheTimeout: -1 });
      const t = new Promise((_, rej) => setTimeout(() => rej(new Error('timeout')), 6000));
      const [cid, c2] = await Promise.race([Promise.all([p.send('eth_chainId', []), p.getCode(CREATE2)]), t]);
      if (Number(cid) !== leg.chainId) { rec.probe = `${rpc}: chainId ${Number(cid)} != ${leg.chainId}`; continue; }
      if (c2 === '0x') { rec.status = 'no_factory'; rec.probe = `${rpc}: CREATE2 deployer absent — deploy Nick's factory first`; return rec; }
      const [fc, tc, bc] = await Promise.race([Promise.all([p.getCode(factoryAddr), p.getCode(tokenAddr), bridgeAddr ? p.getCode(bridgeAddr) : Promise.resolve('0x')]), t]);
      rec.live = { factory: fc !== '0x', token: tc !== '0x', bridge: bc !== '0x' };
      rec.status = rec.live.bridge && rec.live.token ? 'live' : (rec.live.factory || rec.live.token ? 'partial' : 'not-deployed');
      rec.probe = `${rpc}: ok`;
      return rec;
    } catch (e) { rec.probe = `${rpc}: ${e.message}`; }
  }
  rec.status = 'rpc_unreachable';
  return rec;
}

const familyLegs = new Set((ASSET.legs || []).map(String));
const wanted = legs.legs.filter((l) => familyLegs.has(String(l.chainId)) && (!ONLY.length || ONLY.includes(String(l.chainId))));
const out = [];
for (const leg of wanted) { const r = await probe(leg); out.push(r); }
const w = (s, n) => String(s ?? '').padEnd(n);
console.log(`${w('chain', 7)} ${w('name', 16)} ${w('status', 16)} probe`);
for (const r of out) console.log(`${w(r.chainId, 7)} ${w(r.name, 16)} ${w(r.status, 16)} ${r.probe ?? ''}`);
// write back statuses only (keep the file human-curated otherwise)
for (const r of out) { const l = legs.legs.find((x) => x.chainId === r.chainId); l.status = r.status; l.lastProbe = r.probe; l.predicted = { ...(l.predicted || {}), [ASSET_ID]: r.predicted }; }
legs.predictedAddresses = legs.predictedAddresses || {};
legs.predictedAddresses[ASSET_ID] = { saltTag: SALT_TAG, factory: factoryAddr, token: tokenAddr, bridge: bridgeAddr, lockbox: lockboxAddr, inputs: { owner: OWNER, deployer: DEPLOYER, attesters: ATTESTERS, threshold: THRESHOLD, tokenName: TOKEN_NAME, tokenSymbol: TOKEN_SYMBOL, tokenDecimals: TOKEN_DECIMALS, canonical } };
if (ASSET.status !== 'live') ASSET.status = out.every((r) => r.status === 'live') && out.length ? 'live' : (out.some((r) => r.status === 'live' || r.status === 'partial') ? 'partial' : ASSET.status);
writeFileSync(legsPath, JSON.stringify(legs, null, 2) + '\n');
console.log(`\nwrote ${legsPath}`);

if (PLAN) {
  const signer = KEY_ENV ? `--private-key $${KEY_ENV}` : `--ledger --sender ${DEPLOYER}`;
  const ids = wanted.map((l) => l.chainId);
  const env = [`SALT_TAG=${SALT_TAG}`, `OWNER=${OWNER}`, `ATTESTERS=${ATTESTERS.join(',') || '<a1>,<a2>,<a3>'}`, `THRESHOLD=${THRESHOLD || '<majority>'}`,
    `TOKEN_NAME="${TOKEN_NAME}"`, `TOKEN_SYMBOL=${TOKEN_SYMBOL}`, `TOKEN_DECIMALS=${TOKEN_DECIMALS}`,
    `MINT_LIMIT=${ASSET.mintLimit ?? '<per-day, what you can afford to lose>'}`, `BURN_LIMIT=${ASSET.burnLimit ?? '<per-day>'}`].join(' ');
  console.log(`\n# OWNER PLAN — ${legs.name ?? 'SPINBRIDGE'} · asset ${ASSET_ID} · run from contracts/ after \`forge build\`. Nothing here has been sent.`);
  console.log(`# Same inputs on every leg, or the addresses will not match. Check each leg's status above first.`);
  for (const l of wanted) {
    const r = out.find((x) => x.chainId === l.chainId);
    const rpc = (rpcsOf(l)[0] ?? '<rpc>');
    const canon = /canonical/.test(l.role) ? (canonical || ASSET.canonical?.deploy || '<canonical address>') : 'none';
    const peers = ids.filter((x) => x !== l.chainId).join(',');
    console.log(`\n## ${l.chainId} ${l.name} (${l.role}) — ${r?.status ?? '?'}`);
    if (r?.status === 'live') { console.log('   already live at the predicted addresses: nothing to run'); continue; }
    console.log(`   ${env} \\\n     PEER_CHAIN_IDS=${peers} CANONICAL=${canon} \\\n     forge script script/DeploySpinBridge.s.sol --rpc-url ${rpc} --broadcast --slow ${signer}`);
  }
  const relayer = { threshold: THRESHOLD || 2, pollIntervalMs: 2000, confirmations: 2, stateFile: './state.json',
    petrolstation: 'http://127.0.0.1:4029/petrolstation/latest.json',
    chains: wanted.map((l) => ({ chainId: l.chainId, name: l.name, rpc: (rpcsOf(l)[0] ?? '<rpc>'), bridge: bridgeAddr ?? '<bridge>', fromBlock: '<deploy block>' })) };
  console.log(`\n## relayer/config.json (no keys — attesters: SPINBRIDGE_ATTESTER_PKS, relayer: SPINBRIDGE_RELAYER_PK, env only)`);
  console.log(JSON.stringify(relayer, null, 2));
  console.log(`\n## then
  1. node deploy/deploy-multichain.mjs --legs ${legsPath.replace(ROOT + '/', '')}     → every leg 'live' at the same addresses
  2. owner: transferOwnership(<multisig>) on each bridge and token → the multisig acceptOwnership (two-step)
  3. start ≥ THRESHOLD attesters (relayer.mjs --role attester --live) on independent hosts, and ≥ 1 relayer (--role relayer --live)
  4. canary: sendCanonical a small amount, watch it delivered (relayer state lists pooled-but-undelivered opIds)
  5. professional audit before limits above trivial amounts (docs/SECURITY.md)`);
}
