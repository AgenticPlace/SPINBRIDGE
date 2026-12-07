#!/usr/bin/env node
// token-selftest.mjs — the Create3d address math against pinned vectors. No RPC. The same constants are asserted by
// contracts/test-create3d/SpinXERC20Create3dFactory.t.sol (test_PinnedVectors_matchTheOffChainPredictor), which runs
// the published Create3d bytecode; V_ADDRESS_OF was also read from the live factory on Base Sepolia (2026-12-07).
import { readFileSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';
import ethers, { keccak256 } from '../relayer/ethers.mjs';
import * as L from './create3d-logic.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
let pass = 0, fail = 0;
const eq = (name, got, want) => { const ok = String(got).toLowerCase() === String(want).toLowerCase(); ok ? pass++ : fail++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : `\n       got  ${got}\n       want ${want}`}`); };
const ne = (name, a, b) => { const ok = String(a).toLowerCase() !== String(b).toLowerCase(); ok ? pass++ : fail++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}`); };

const D = '0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169';
const SCIENTIFIC = '0x99999923fAb5D50Df0F3b2F89a49d18EC82Bea79';
const art = JSON.parse(readFileSync(resolve(ROOT, 'contracts/artifacts/create3d/Create3d.json'), 'utf8'));

eq('the published Create3d creation code lands at the canonical address', L.create3dFactoryAddress(art.bytecode), L.CREATE3D);
eq('proxy initcode hash', keccak256(L.PROXY_INITCODE), '0x21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f');
eq('Create3d.addressOf(bankon.eth, keccak("spinbridge.vector"))', L.create3dAddress(D, ethers.id('spinbridge.vector')), '0x8dC7ED11F09a8B903847dD5d6B8FC3F56Fc17A5A');

const sci = L.predictFamily({ saltTag: 'spinbridge.v1', deployer: D, symbol: 'xSCI', decimals: 18, canonical: SCIENTIFIC });
const war = L.predictFamily({ saltTag: 'spinbridge.v1', deployer: D, symbol: 'xwAR', decimals: 12 });
eq('token factory', sci.factory, '0x3E297B24d242Cd014573C6ddC845c67F3D0A178A');
eq('xSCI token', sci.token, '0x7994F9aee09350376F65CAC6CFde68eE24b4921E');
eq('xSCI lockbox over SCIEN·TIFIC', sci.lockbox, '0x95808355A8526152b585b282a3CceD61E5993596');
eq('xwAR token', war.token, '0x9c3430Bd19a680cc33303bB5FD9deF503Ed32599');
eq('families share one factory', war.factory, sci.factory);
eq('no canonical, no lockbox', war.lockbox, null);

const base = { saltTag: 'spinbridge.v1', deployer: D, symbol: 'xSCI', decimals: 18 };
ne('another deployer, another token', L.predictFamily({ ...base, deployer: '0x000000000000000000000000000000000000bEEF' }).token, sci.token);
ne('another salt tag, another token', L.predictFamily({ ...base, saltTag: 'spinbridge.testnet.v1' }).token, sci.token);
ne('another symbol, another token', L.predictFamily({ ...base, symbol: 'xSCi' }).token, sci.token);
ne('other decimals, another token', L.predictFamily({ ...base, decimals: 12 }).token, sci.token);
ne('another Create3d, another token', L.predictFamily({ ...base, create3d: '0x000000000000000000000000000000000000c3c3' }).token, sci.token);

// a mined salt: reproducible, and it is the address the predictor then gives
const mined = L.mineTokenSalt(base, { prefix: 'c0', max: 20000 });
eq('a salt is found for the prefix c0', mined && mined.token.slice(2, 4).toLowerCase(), 'c0');
eq('the mined salt gives that token', L.predictFamily({ ...base, tokenSalt: mined.salt }).token, mined.token);
eq('the search is reproducible', L.mineTokenSalt(base, { prefix: 'c0', max: 20000 }).salt, mined.salt);
ne('the mined salt is good for one deployer only', L.predictFamily({ ...base, deployer: '0x000000000000000000000000000000000000bEEF', tokenSalt: mined.salt }).token, mined.token);
eq('an impossible search returns null', L.mineTokenSalt(base, { prefix: 'ffffffffff', max: 50 }), null);

// factoryRuntime fills the one immutable: a 3-byte "runtime" with a 20-byte hole at offset 1
const fake = { deployedBytecode: { object: '0xaa' + '00'.repeat(20) + 'bb', immutableReferences: { 7: [{ start: 1, length: 20 }] } } };
eq('factoryRuntime fills the CREATE3D immutable', L.factoryRuntime(fake), '0xaa' + L.CREATE3D.slice(2).toLowerCase() + 'bb');

console.log(`\ntoken selftest: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
