// create3d-logic.mjs — PURE address math for the Create3d token path. No RPC, no artifacts, no keys.
//
// A Create3d address is a function of (Create3d factory, deployer, salt) only:
//   ns     = keccak256(deployer ++ salt)                                   (Create3d._namespaced)
//   proxy  = CREATE2(create3d, ns, keccak256(PROXY_INITCODE))
//   target = CREATE(proxy, nonce 1)
// The salts below are exactly those of contracts/src/token/SpinXERC20Create3dFactory.sol and
// contracts/script/DeployToken.s.sol; deploy/token-selftest.mjs pins them to the same vectors the forge
// tests assert (contracts/test-create3d/).
import ethers, { AbiCoder, keccak256, getAddress } from '../relayer/ethers.mjs';

export const CREATE3D = '0xa5A2581d564248801cc5e06DbB764c99c170320A';
export const CREATE3D_RUNTIME_HASH = '0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7';
export const CREATE3D_FACTORY_SALT = ethers.id('deltaverse.create3d.v1');
export const NICK_CREATE2 = '0x4e59b44847b379578588920cA78FbF26c0B4956C';
export const PROXY_INITCODE = '0x67363d3d37363d34f03d5260086018f3';
export const TOKEN_TAG = ethers.id('spinbridge.create3d.token');
export const LOCKBOX_TAG = ethers.id('spinbridge.create3d.lockbox');
export const SUFFIX = { factory: '.create3d-factory', token: '.token', lockbox: '.lockbox', mockCanonical: '.mock-canonical', mockWar: '.mock-war' };

const enc = (types, vals) => AbiCoder.defaultAbiCoder().encode(types, vals);

/** keccak256(abi.encodePacked(saltTag, suffix)) — the script's salt for one role. */
export const tagSalt = (saltTag, suffix) => keccak256(ethers.concat([ethers.toUtf8Bytes(saltTag), ethers.toUtf8Bytes(suffix)]));

/** Where Create3d itself lands when placed through Nick's CREATE2 proxy from `creationCode`. */
export const create3dFactoryAddress = (creationCode) => ethers.getCreate2Address(NICK_CREATE2, CREATE3D_FACTORY_SALT, keccak256(creationCode));

/** Create3d.addressOf(deployer, salt). */
export function create3dAddress(deployer, salt, create3d = CREATE3D) {
  const ns = keccak256(ethers.concat([getAddress(deployer), salt]));
  const proxy = ethers.getCreate2Address(getAddress(create3d), ns, keccak256(PROXY_INITCODE));
  return ethers.getCreateAddress({ from: proxy, nonce: 1 });
}

/** SpinXERC20Create3dFactory._tokenSalt */
export const tokenSalt = (deployer, salt, symbol, decimals) =>
  keccak256(enc(['bytes32', 'address', 'bytes32', 'bytes32', 'uint8'], [TOKEN_TAG, getAddress(deployer), salt, ethers.id(symbol), decimals]));

/** SpinXERC20Create3dFactory._lockboxSalt */
export const lockboxSalt = (token, baseToken, salt) =>
  keccak256(enc(['bytes32', 'bytes32', 'address', 'address'], [LOCKBOX_TAG, salt, getAddress(token), getAddress(baseToken)]));

/**
 * Every address of one token family for one deployer. Nothing here depends on the token's name, its owner,
 * its limits or the compiler build.
 * @param {{saltTag:string, deployer:string, symbol:string, decimals:number, canonical?:string|null, create3d?:string, tokenSalt?:string}} i
 *        tokenSalt replaces keccak256(saltTag ++ ".token"): a salt mined for a vanity address (deploy/token-vanity.mjs).
 */
export function predictFamily(i) {
  const create3d = i.create3d || CREATE3D;
  const factory = create3dAddress(i.deployer, tagSalt(i.saltTag, SUFFIX.factory), create3d);
  const token = create3dAddress(factory, tokenSalt(i.deployer, i.tokenSalt || tagSalt(i.saltTag, SUFFIX.token), i.symbol, i.decimals), create3d);
  const lockbox = i.canonical ? create3dAddress(factory, lockboxSalt(token, i.canonical, tagSalt(i.saltTag, SUFFIX.lockbox)), create3d) : null;
  return { create3d, factory, token, lockbox };
}

/** The runtime code a build of SpinXERC20Create3dFactory has once its one immutable (CREATE3D) is filled in. */
export function factoryRuntime(artifact, create3d = CREATE3D) {
  let code = artifact.deployedBytecode.object.replace(/^0x/, '');
  const word = getAddress(create3d).slice(2).toLowerCase().padStart(64, '0');
  for (const refs of Object.values(artifact.deployedBytecode.immutableReferences || {})) {
    for (const { start, length } of refs) code = code.slice(0, start * 2) + word.slice(64 - length * 2) + code.slice((start + length) * 2);
  }
  return '0x' + code;
}

/**
 * Search for a token salt whose address matches. The search is pure arithmetic: a Create3d address does not depend
 * on the token's code, so nothing is compiled and a found salt stays good across rebuilds. It is good for ONE
 * (Create3d, deployer, saltTag, symbol, decimals): change any of them and the address is another.
 * Salts tried are keccak256(seed ++ uint256 counter), so a result can be reproduced from (seed, n).
 * @param {{saltTag:string, deployer:string, symbol:string, decimals:number, create3d?:string}} i
 * @param {{prefix?:string, suffix?:string, seed?:string, start?:number, max?:number}} want  hex digits, no 0x, any case
 * @returns {{salt:string, token:string, n:number, tries:number}|null}
 */
export function mineTokenSalt(i, want) {
  const prefix = (want.prefix || '').toLowerCase(), suffix = (want.suffix || '').toLowerCase();
  if (!/^[0-9a-f]*$/.test(prefix + suffix) || prefix.length + suffix.length > 40) throw new Error('prefix/suffix must be hex digits');
  const create3d = i.create3d || CREATE3D;
  const factory = create3dAddress(i.deployer, tagSalt(i.saltTag, SUFFIX.factory), create3d);
  const seed = ethers.id(want.seed ?? `${i.saltTag}.token.vanity`);
  const start = want.start ?? 0, max = want.max ?? 2_000_000;
  for (let n = start; n < start + max; n++) {
    const salt = keccak256(enc(['bytes32', 'uint256'], [seed, n]));
    const token = create3dAddress(factory, tokenSalt(i.deployer, salt, i.symbol, i.decimals), create3d);
    const hex = token.slice(2).toLowerCase();
    if (hex.startsWith(prefix) && hex.endsWith(suffix)) return { salt, token, n, tries: n - start + 1 };
  }
  return null;
}
