#!/usr/bin/env node
/*
 * token-deploy.mjs — the Create3d token path's PREDICT / STATUS / PLAN tool. It never signs and has no --live.
 *
 * For one asset family (deploy/spinbridge-legs.json → assets) it
 *   1. predicts the Create3d addresses of the token factory, the token and the lockbox. They are a function of
 *      (Create3d, deployer, SALT_TAG, symbol, decimals) only, so no build is needed and none can move them;
 *   2. probes every leg: is Create3d there with the canonical code, is the factory the same code on every
 *      chain, and is the token at the predicted address the token we mean (symbol, decimals, factory, owner,
 *      lockbox, the bridge's limits);
 *   3. with --plan, prints the forge command the owner runs per leg (contracts/script/DeployToken.s.sol).
 *
 *   node deploy/token-deploy.mjs --offline                         # predict only
 *   node deploy/token-deploy.mjs --asset xwar                      # probe every leg of another family
 *   node deploy/token-deploy.mjs --legs deploy/spinbridge-testnet-legs.json --plan --key-env DEPLOYER_PK
 *   node deploy/token-deploy.mjs --local 31337=http://127.0.0.1:8555,31338=http://127.0.0.1:8556 --canonical-chain 31337 --json
 *
 * env: SALT_TAG, DEPLOYER (the broadcaster; the address is bound to it), OWNER, BRIDGE (a SpinBridge whose limits
 * to read), TOKEN_NAME / TOKEN_SYMBOL / TOKEN_DECIMALS (override the family), TOKEN_SALT (a mined salt), CREATE3D, RPC_MAP.
 */
import { readFileSync, existsSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { keccak256, JsonRpcProvider, Contract } from '../relayer/ethers.mjs';
import { CREATE3D, CREATE3D_RUNTIME_HASH, SUFFIX, tagSalt, create3dAddress, predictFamily, factoryRuntime } from './create3d-logic.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const argv = process.argv.slice(2);
const flag = (f) => argv.includes(f);
const opt = (f, d) => { const i = argv.indexOf(f); return i >= 0 && argv[i + 1] ? argv[i + 1] : d; };
const OFFLINE = flag('--offline'), PLAN = flag('--plan'), JSON_OUT = flag('--json');
const ONLY = opt('--chains', '').split(',').map((s) => s.trim()).filter(Boolean);
const KEY_ENV = opt('--key-env', '');
const ASSET_ID = opt('--asset', 'xsci');
const LOCAL = opt('--local', '').split(',').filter(Boolean).map((p) => { const [id, rpc] = p.split('='); return { chainId: Number(id), name: `local-${id}`, role: 'local', rpc: [rpc] }; });
const log = (...a) => { if (!JSON_OUT) console.log(...a); };

const legsPath = resolve(opt('--legs', resolve(HERE, 'spinbridge-legs.json')));
const legs = JSON.parse(readFileSync(legsPath, 'utf8'));
const rpcMapPath = process.env.RPC_MAP || '/home/hacker/DeltaVerse/deploy/rpc-map.json';
const rpcMap = existsSync(rpcMapPath) ? JSON.parse(readFileSync(rpcMapPath, 'utf8')).chains : {};
const rpcsOf = (leg) => [...new Set([...(leg.rpc || []), ...(rpcMap[String(leg.chainId)]?.rpc || [])])];

const ASSET = (legs.assets || {})[ASSET_ID];
if (!ASSET) { console.error(`unknown asset family ${ASSET_ID}; known: ${Object.keys(legs.assets || {}).join(', ')}`); process.exit(2); }
const SALT_TAG = process.env.SALT_TAG || legs.saltTag || 'spinbridge.v1';
const OWNER = process.env.OWNER || '0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169'; // bankon.eth (OVERLORD) by default
const DEPLOYER = process.env.DEPLOYER || OWNER;
const BRIDGE = process.env.BRIDGE || null;
const C3 = process.env.CREATE3D || CREATE3D;
const TOKEN_NAME = process.env.TOKEN_NAME || ASSET.tokenName;
const TOKEN_SYMBOL = process.env.TOKEN_SYMBOL || ASSET.tokenSymbol;
const TOKEN_DECIMALS = Number(process.env.TOKEN_DECIMALS || ASSET.decimals || 18);

// The canonical asset: a real address, or a mock this path deploys through Create3d (so its address is known too).
const MOCKS = { 'deploy-mock': SUFFIX.mockCanonical, 'deploy-mock-war': SUFFIX.mockWar };
const canonMode = process.env.CANONICAL || ASSET.canonical?.address || ASSET.canonical?.deploy || null;
const canonical = !canonMode || canonMode === 'none' ? null : (MOCKS[canonMode] ? create3dAddress(DEPLOYER, tagSalt(SALT_TAG, MOCKS[canonMode]), C3) : canonMode);
const canonicalChain = opt('--canonical-chain', null) ?? ASSET.canonical?.chainId ?? null; // which leg holds the canonical asset and the lockbox
const TOKEN_SALT = process.env.TOKEN_SALT || null; // a mined salt (deploy/token-vanity.mjs); default keccak256(SALT_TAG ++ ".token")
const P = predictFamily({ saltTag: SALT_TAG, deployer: DEPLOYER, symbol: TOKEN_SYMBOL, decimals: TOKEN_DECIMALS, canonical, create3d: C3, tokenSalt: TOKEN_SALT });

// What the factory's code must be, if the create3d profile has been built (FOUNDRY_PROFILE=create3d forge build).
const artPath = resolve(ROOT, 'contracts/out-create3d/SpinXERC20Create3dFactory.sol/SpinXERC20Create3dFactory.json');
const expectedFactoryHash = existsSync(artPath) ? keccak256(factoryRuntime(JSON.parse(readFileSync(artPath, 'utf8')), C3)) : null;

log(`SPINBRIDGE tokens through Create3d — predict/status (never signs)`);
log(`  asset=${ASSET_ID} token=${TOKEN_SYMBOL} (${TOKEN_DECIMALS} dec) saltTag=${SALT_TAG} deployer=${DEPLOYER}`);
log(`  create3d ${P.create3d}`);
log(`  factory  ${P.factory}${expectedFactoryHash ? `  code ${expectedFactoryHash.slice(0, 18)}… (this build)` : ''}`);
log(`  token    ${P.token}${TOKEN_SALT ? `  (TOKEN_SALT ${TOKEN_SALT})` : ''}`);
log(`  lockbox  ${P.lockbox ?? '(no canonical asset known)'}${P.lockbox ? `  over ${canonical} (canonical leg only)` : ''}`);
log('');

const TOKEN_ABI = ['function name() view returns (string)', 'function symbol() view returns (string)', 'function decimals() view returns (uint8)',
  'function owner() view returns (address)', 'function FACTORY() view returns (address)', 'function lockbox() view returns (address)',
  'function mintingMaxLimitOf(address) view returns (uint256)', 'function burningMaxLimitOf(address) view returns (uint256)'];

async function probe(leg) {
  const isCanon = canonicalChain != null ? Number(canonicalChain) === leg.chainId : /canonical/.test(leg.role || '');
  const rec = { chainId: leg.chainId, name: leg.name, role: leg.role, predicted: { ...P, lockbox: isCanon ? P.lockbox : null }, issues: [] };
  if (OFFLINE) { rec.status = 'not-probed'; rec.probe = 'offline'; return rec; }
  const rpcs = rpcsOf(leg).slice(0, 3);
  if (!rpcs.length) { rec.status = 'rpc_unreachable'; rec.probe = 'no rpc known'; return rec; }
  for (const rpc of rpcs) {
    try {
      const p = new JsonRpcProvider(rpc, leg.chainId, { staticNetwork: true, cacheTimeout: -1 });
      const timeout = new Promise((_, rej) => setTimeout(() => rej(new Error('timeout')), 8000));
      const [cid, c3code, fcode, tcode] = await Promise.race([Promise.all([p.send('eth_chainId', []), p.getCode(P.create3d), p.getCode(P.factory), p.getCode(P.token)]), timeout]);
      if (Number(cid) !== leg.chainId) { rec.probe = `${rpc}: chainId ${Number(cid)} != ${leg.chainId}`; continue; }
      rec.probe = `${rpc}: ok`;
      if (c3code === '0x') { rec.status = 'no_create3d'; rec.issues.push('Create3d is not on this chain'); return rec; }
      if (keccak256(c3code) !== CREATE3D_RUNTIME_HASH) { rec.status = 'wrong_create3d'; rec.issues.push('code at the Create3d address is not the canonical runtime'); return rec; }
      rec.live = { factory: fcode !== '0x', token: tcode !== '0x' };
      rec.factoryCodeHash = fcode === '0x' ? null : keccak256(fcode);
      if (rec.factoryCodeHash && expectedFactoryHash && rec.factoryCodeHash !== expectedFactoryHash) rec.issues.push('the factory is not this build');
      if (rec.live.token) {
        const t = new Contract(P.token, TOKEN_ABI, p);
        const [name, symbol, decimals, owner, fac, lockbox] = await Promise.race([Promise.all([t.name(), t.symbol(), t.decimals(), t.owner(), t.FACTORY(), t.lockbox()]), timeout]);
        rec.token = { name, symbol, decimals: Number(decimals), owner, factory: fac, lockbox };
        if (symbol !== TOKEN_SYMBOL || Number(decimals) !== TOKEN_DECIMALS) rec.issues.push(`the token address holds ${symbol}/${decimals}`);
        if (fac.toLowerCase() !== P.factory.toLowerCase()) rec.issues.push('the token is not this factory\'s');
        if (isCanon && P.lockbox && lockbox.toLowerCase() !== P.lockbox.toLowerCase()) rec.issues.push(lockbox === ethers.ZeroAddress ? 'no lockbox yet on the canonical leg' : 'the lockbox is not the predicted one');
        if (!isCanon && lockbox !== ethers.ZeroAddress) rec.issues.push('a lockbox on a leg that is not canonical');
        if (BRIDGE) { const [m, b] = await Promise.all([t.mintingMaxLimitOf(BRIDGE), t.burningMaxLimitOf(BRIDGE)]); rec.token.bridgeLimits = { mint: m.toString(), burn: b.toString() }; }
      }
      rec.status = rec.issues.length && rec.live.token ? 'mismatch' : rec.live.token ? 'live' : rec.live.factory ? 'partial' : 'not-deployed';
      return rec;
    } catch (e) { rec.probe = `${rpc}: ${e.shortMessage || e.message}`; }
  }
  rec.status = 'rpc_unreachable';
  return rec;
}

const familyLegs = new Set((ASSET.legs || []).map(String));
const wanted = LOCAL.length ? LOCAL : legs.legs.filter((l) => familyLegs.has(String(l.chainId)) && (!ONLY.length || ONLY.includes(String(l.chainId))));
const out = [];
for (const leg of wanted) out.push(await probe(leg));

// One address means one token only if the factory is the same code everywhere, and the token the same shape.
const hashes = new Set(out.map((r) => r.factoryCodeHash).filter(Boolean));
const parity = { factoryCode: hashes.size <= 1, owners: [...new Set(out.map((r) => r.token?.owner).filter(Boolean))] };
if (!parity.factoryCode) for (const r of out) if (r.factoryCodeHash) { r.issues.push('the factory code differs between chains'); if (r.status === 'live') r.status = 'mismatch'; }

if (JSON_OUT) { console.log(JSON.stringify({ asset: ASSET_ID, saltTag: SALT_TAG, deployer: DEPLOYER, predicted: P, canonical, expectedFactoryHash, parity, legs: out }, null, 2)); }
else {
  const w = (s, n) => String(s ?? '').padEnd(n);
  log(`${w('chain', 9)} ${w('name', 18)} ${w('status', 16)} notes`);
  for (const r of out) log(`${w(r.chainId, 9)} ${w(r.name, 18)} ${w(r.status, 16)} ${[r.token ? `owner ${r.token.owner}` : '', ...r.issues, r.status === 'rpc_unreachable' ? r.probe : ''].filter(Boolean).join('; ')}`);
  if (parity.owners.length > 1) log(`\nnote: the token has ${parity.owners.length} different owners across chains (the owner is not part of the address)`);
}

if (PLAN && !JSON_OUT) {
  const signer = KEY_ENV ? `--private-key $${KEY_ENV}` : `--ledger --sender ${DEPLOYER}`;
  const ids = wanted.map((l) => l.chainId);
  console.log(`\n# OWNER PLAN — ${legs.name ?? 'SPINBRIDGE'} · asset ${ASSET_ID} through Create3d · run from contracts/. Nothing here has been sent.`);
  console.log(`# The broadcaster must be ${DEPLOYER} on every leg: the address is bound to it. Name, owner and limits may differ per leg.`);
  for (const l of wanted) {
    const r = out.find((x) => x.chainId === l.chainId);
    console.log(`\n## ${l.chainId} ${l.name} (${l.role}) — ${r?.status ?? '?'}`);
    if (r?.status === 'live') { console.log('   the token is live at the predicted address: nothing to run'); continue; }
    if (r?.status === 'no_create3d' || r?.status === 'wrong_create3d') { console.log(`   STOP: ${r.issues[0]}. This leg cannot take the Create3d path until the canonical factory is placed.`); continue; }
    const canon = r?.predicted.lockbox ? (ASSET.canonical?.address || ASSET.canonical?.deploy || '<canonical address>') : 'none';
    const env = [`SALT_TAG=${SALT_TAG}`, ...(TOKEN_SALT ? [`TOKEN_SALT=${TOKEN_SALT}`] : []), `OWNER=${OWNER}`, `TOKEN_NAME="${TOKEN_NAME}"`, `TOKEN_SYMBOL=${TOKEN_SYMBOL}`, `TOKEN_DECIMALS=${TOKEN_DECIMALS}`,
      `BRIDGE=${BRIDGE ?? '<SpinBridge on this chain>'}`, `MINT_LIMIT=${ASSET.mintLimit ?? '<per day>'}`, `BURN_LIMIT=${ASSET.burnLimit ?? '<per day>'}`,
      `PEER_CHAIN_IDS=${ids.filter((x) => x !== l.chainId).join(',')}`, `CANONICAL=${canon}`].join(' ');
    console.log(`   FOUNDRY_PROFILE=create3d ${env} \\\n     forge script script/DeployToken.s.sol --rpc-url ${rpcsOf(l)[0] ?? '<rpc>'} --broadcast --slow ${signer}`);
  }
  console.log(`\n## then\n  node deploy/token-deploy.mjs --legs ${legsPath.replace(ROOT + '/', '')} --asset ${ASSET_ID}    → every leg 'live', no notes`);
}
if (out.some((r) => r.status === 'mismatch' || r.status === 'wrong_create3d')) process.exitCode = 1;
