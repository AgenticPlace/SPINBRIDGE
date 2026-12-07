#!/usr/bin/env node
/*
 * token-vanity.mjs — find a TOKEN_SALT that puts a token at an address with a chosen prefix and/or suffix.
 * It never signs and touches no chain. A Create3d address does not depend on the token's code, so the search needs
 * no build and its result survives every rebuild. The salt is good for ONE (deployer, SALT_TAG, symbol, decimals).
 *
 *   node deploy/token-vanity.mjs --asset xsci --prefix 9999
 *   DEPLOYER=0x… node deploy/token-vanity.mjs --asset xwar --prefix 27 --suffix 11 --max 5000000
 *
 * Each hex digit asked for multiplies the work by 16 (4 digits ≈ 65 thousand tries, 6 ≈ 17 million).
 * Then: TOKEN_SALT=<salt> on DeployToken.s.sol and on token-deploy.mjs, the same on every chain.
 * env: SALT_TAG, DEPLOYER, TOKEN_SYMBOL, TOKEN_DECIMALS, CREATE3D.
 */
import { readFileSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import { CREATE3D, mineTokenSalt } from './create3d-logic.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const opt = (f, d) => { const i = argv.indexOf(f); return i >= 0 && argv[i + 1] ? argv[i + 1] : d; };
const legs = JSON.parse(readFileSync(resolve(opt('--legs', resolve(HERE, 'spinbridge-legs.json'))), 'utf8'));
const ASSET = (legs.assets || {})[opt('--asset', 'xsci')];
if (!ASSET) { console.error(`unknown asset family; known: ${Object.keys(legs.assets || {}).join(', ')}`); process.exit(2); }
const prefix = opt('--prefix', '').replace(/^0x/, ''), suffix = opt('--suffix', '');
if (!prefix && !suffix) { console.error('give --prefix and/or --suffix (hex digits)'); process.exit(2); }

const i = {
  saltTag: process.env.SALT_TAG || legs.saltTag || 'spinbridge.v1',
  deployer: process.env.DEPLOYER || '0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169', // bankon.eth by default
  symbol: process.env.TOKEN_SYMBOL || ASSET.tokenSymbol,
  decimals: Number(process.env.TOKEN_DECIMALS || ASSET.decimals || 18),
  create3d: process.env.CREATE3D || CREATE3D,
};
const max = Number(opt('--max', 2_000_000)), start = Number(opt('--start', 0));
console.log(`searching: ${i.symbol} (${i.decimals} dec) deployer=${i.deployer} saltTag=${i.saltTag} prefix=${prefix || '-'} suffix=${suffix || '-'} tries ${start}…${start + max}`);
const t0 = Date.now();
const r = mineTokenSalt(i, { prefix, suffix, start, max, seed: opt('--seed', undefined) });
const secs = ((Date.now() - t0) / 1000).toFixed(1);
if (!r) { console.log(`not found in ${max} tries (${secs} s). Continue with --start ${start + max}, or ask for fewer digits.`); process.exit(1); }
console.log(`found after ${r.tries} tries (${secs} s)`);
console.log(`  token      ${r.token}`);
console.log(`  TOKEN_SALT ${r.salt}`);
console.log(`\nThis salt is good only for deployer ${i.deployer}, SALT_TAG ${i.saltTag}, symbol ${i.symbol}, ${i.decimals} decimals.`);
