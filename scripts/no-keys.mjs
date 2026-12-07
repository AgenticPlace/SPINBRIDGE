#!/usr/bin/env node
/*
 * no-keys.mjs — fail if a private key is written in the repository.
 * Every 64-hex-digit literal in the tracked and untracked-but-not-ignored files is treated as a candidate key: its
 * address is derived, and the check fails when that address is (a) one of the well-known local dev accounts
 * (anvil / hardhat, the first ten), or (b) written anywhere in the repository — a key beside its own address is a
 * key in use. Hashes and salts are 64 hex digits too, but their "addresses" match nothing, so they pass.
 * This file lists ADDRESSES only. Usage: node scripts/no-keys.mjs
 */
import { execFileSync } from 'child_process';
import { readFileSync, statSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers from '../relayer/ethers.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const DEV = [ // public addresses of the default local dev accounts; their keys are public knowledge and belong in no file
  '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266', '0x70997970C51812dc3A010C7d01b50e0d17dc79C8',
  '0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC', '0x90F79bf6EB2c4f870365E785982E1f101E93b906',
  '0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65', '0x9965507D1a55bcC2695C58ba16FB37d819B0A4dc',
  '0x976EA74026E726554dB657fA54763abd0C3a0aa9', '0x14dC79964da2C08b23698B3D3cc7Ca32193d9955',
  '0x23618e81E3f5cdF7f54C3d65f7FBc0aBf5B21E8f', '0xa0Ee7A142d267C1f36714E4a8F75612F20a79720',
].map((a) => a.toLowerCase());

const files = execFileSync('git', ['ls-files', '-co', '--exclude-standard', '-z'], { cwd: ROOT, encoding: 'utf8', maxBuffer: 1 << 26 }).split('\0').filter(Boolean);
const KEY = /(?<![0-9a-fA-F])(?:0x)?([0-9a-fA-F]{64})(?![0-9a-fA-F])/g;
const ADDR = /(?<![0-9a-fA-F])(?:0x)?([0-9a-fA-F]{40})(?![0-9a-fA-F])/g;
const addresses = new Set(DEV), candidates = new Map(); // key hex → [file:line]
let read = 0;
for (const f of files) {
  const p = resolve(ROOT, f);
  let text;
  try { if (statSync(p).size > 4_000_000) continue; text = readFileSync(p, 'utf8'); } catch { continue; }
  if (text.includes('\u0000')) continue; // binary
  read++;
  for (const m of text.matchAll(ADDR)) addresses.add('0x' + m[1].toLowerCase());
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) for (const m of lines[i].matchAll(KEY)) {
    const k = m[1].toLowerCase();
    if (!candidates.has(k)) candidates.set(k, []);
    candidates.get(k).push(`${f}:${i + 1}`);
  }
}
const found = [];
for (const [k, where] of candidates) {
  let a;
  try { a = ethers.computeAddress('0x' + k).toLowerCase(); } catch { continue; } // not a valid secp256k1 scalar
  if (addresses.has(a)) found.push({ address: a, dev: DEV.includes(a), where });
}
for (const x of found) console.log(`KEY  the private key of ${x.address}${x.dev ? ' (a public dev account)' : ''} is written at ${x.where.join(', ')}`);
console.log(`no-keys: ${read} files, ${candidates.size} 64-hex literals checked against ${addresses.size} addresses: ${found.length} key(s) found`);
process.exit(found.length ? 1 : 0);
