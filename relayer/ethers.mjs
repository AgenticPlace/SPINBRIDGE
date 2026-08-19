// ethers.mjs — resolve ethers v6 without a network install.
// Order: $SPINBRIDGE_ETHERS (path to a UMD/CJS build) → the DeltaVerse vendored UMD → `ethers` from
// node_modules (npm i ethers@6). Nothing is fetched from a CDN (house rule: clean-room, vendored).
import { createRequire } from 'module';
import { existsSync } from 'fs';
const require = createRequire(import.meta.url);
const candidates = [
  process.env.SPINBRIDGE_ETHERS,
  '/home/hacker/DeltaVerse/vendor/ethers.umd.min.js',
].filter(Boolean);
let ethers = null;
for (const c of candidates) {
  if (existsSync(c)) { ethers = require(c); break; }
}
if (!ethers) {
  try { ethers = require('ethers'); } catch (e) {
    throw new Error('ethers v6 not found: set SPINBRIDGE_ETHERS=/path/to/ethers.umd.min.js or `npm i ethers@6` in relayer/');
  }
}
if (!ethers.TypedDataEncoder || !ethers.Wallet) throw new Error('ethers v6 API expected (TypedDataEncoder, Wallet)');
export default ethers;
export const {
  TypedDataEncoder, Wallet, JsonRpcProvider, Contract, Interface, AbiCoder,
  keccak256, getAddress, isAddress, verifyTypedData, Signature, id, toBeHex, ZeroAddress,
} = ethers;
