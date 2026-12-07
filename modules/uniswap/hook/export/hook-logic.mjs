// hook-logic.mjs: the HolderFeeHook's settings as plain data. Pure: no network, no dependency, runs in node and
// in a browser. The rules are the constructor's (src/HolderFeeHook.sol) and the deploy script's; selftest.mjs
// holds them to the contract's ABI.
// Author: Professor Codephreak

export const MAX_LP_FEE = 1_000_000; // LPFeeLibrary.MAX_LP_FEE: 100%, in hundredths of a bip
export const MAX_HOLDINGS = 4;
export const MAX_TRUSTED_ROUTERS = 3;
export const HOOK_FLAGS = 0x1080; // AFTER_INITIALIZE | BEFORE_SWAP, the low 14 bits of the hook's address
export const ZERO = '0x0000000000000000000000000000000000000000';

/** The golden pair and the rung between them, in pips: 0.1618%, 0.1%, 0.0618%, 0.0382%. */
export const GOLDEN = { base: 1618, rungs: [1000, 618, 382] };

/** Official v4 PoolManagers this module has checked on chain (hook/README.md, "Verified v4 addresses"). */
export const POOL_MANAGERS = {
  11155111: { name: 'Sepolia', poolManager: '0xE03A1074c86CFeDd5C142C4F04F1a1536e203543', rpc: 'https://ethereum-sepolia-rpc.publicnode.com' },
  84532: { name: 'Base Sepolia', poolManager: '0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408', rpc: 'https://sepolia.base.org' },
  1301: { name: 'Unichain Sepolia', poolManager: '0x00B036B58a818B1BC34d502D3fE730Db729e62AC', rpc: 'https://sepolia.unichain.org' },
};

export const SELECTORS = {
  baseFee: '0x6ef25c3a', holdingCount: '0x1bc60eec', holding: '0xbae930cb', feeForSwapper: '0xb77f2316',
  isHolder: '0xd4d7b19a', trustedRouter0: '0x52907e5f', trustedRouter1: '0xb70775d4', trustedRouter2: '0xf11b5ff3',
  accountRegistry: '0xd089e11a', accountImplementation: '0x11464fbe', poolManager: '0xdc4c90d3',
};

export const isAddress = (a) => typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a);
const isZero = (a) => isAddress(a) && /^0x0{40}$/.test(a);
const isPips = (n) => Number.isInteger(n) && n >= 0 && n <= MAX_LP_FEE;

/** 1618 → "0.1618%". A pip is a hundredth of a bip: 1,000,000 pips are 100%. */
export function pipsToPercent(pips) {
  const s = String(pips).padStart(5, '0');
  const whole = s.slice(0, -4), frac = s.slice(-4).replace(/0+$/, '');
  return `${whole}${frac ? '.' + frac : ''}%`;
}

/** "1.5" with 18 decimals → 1500000000000000000n. Throws on anything that is not a plain decimal number. */
export function toBaseUnits(text, decimals) {
  const t = String(text).trim();
  if (!/^\d+(\.\d+)?$/.test(t)) throw new Error(`not a number: "${text}"`);
  const [w, f = ''] = t.split('.');
  if (f.length > decimals) throw new Error(`"${text}" has more than ${decimals} decimal places`);
  return BigInt(w + f.padEnd(decimals, '0'));
}

/**
 * Check settings the way the constructor will. Returns { errors, warnings }: an error means the deploy would
 * revert or the script would stop; a warning is a choice worth a second look.
 * settings = { poolManager, baseFee, holdings: [{ token, minBalance (bigint|string), fee }], accountRegistry,
 *              accountImplementation, trustedRouters: [], deployRouter }
 */
export function validateSettings(s) {
  const errors = [], warnings = [];
  if (!s || typeof s !== 'object') return { errors: ['settings are missing'], warnings };
  if (!isAddress(s.poolManager) || isZero(s.poolManager)) errors.push('poolManager must be the chain\'s v4 PoolManager address');
  if (!isPips(s.baseFee)) errors.push(`baseFee must be a whole number of pips from 0 to ${MAX_LP_FEE}`);
  const hs = Array.isArray(s.holdings) ? s.holdings : [];
  if (hs.length === 0) errors.push('at least one holding is needed');
  if (hs.length > MAX_HOLDINGS) errors.push(`at most ${MAX_HOLDINGS} holdings (${hs.length} given)`);
  hs.forEach((h, i) => {
    const n = i + 1;
    if (!isAddress(h.token) || isZero(h.token)) errors.push(`holding ${n}: token must be a contract address`);
    let min = null;
    try { min = BigInt(h.minBalance); } catch { errors.push(`holding ${n}: least balance must be a whole number of base units`); }
    if (min !== null && min < 1n) errors.push(`holding ${n}: least balance must be 1 or more`);
    if (min !== null && min >= 1n << 256n) errors.push(`holding ${n}: least balance does not fit 256 bits`);
    if (!isPips(h.fee)) errors.push(`holding ${n}: fee must be a whole number of pips`);
    else if (isPips(s.baseFee) && h.fee > s.baseFee) errors.push(`holding ${n}: fee ${h.fee} is above the base fee ${s.baseFee}`);
    else if (isPips(s.baseFee) && h.fee === s.baseFee) warnings.push(`holding ${n}: its fee equals the base fee, so it changes nothing`);
    if (min === 1n) warnings.push(`holding ${n}: a least balance of 1 base unit. For an ERC-20 that is dust anyone can get; it suits an NFT`);
  });
  // a larger balance of the same token should not earn a worse fee
  for (let i = 0; i < hs.length; i++) for (let k = 0; k < hs.length; k++) {
    if (i === k || !isAddress(hs[i].token) || String(hs[i].token).toLowerCase() !== String(hs[k].token).toLowerCase()) continue;
    try {
      if (BigInt(hs[i].minBalance) > BigInt(hs[k].minBalance) && hs[i].fee >= hs[k].fee) warnings.push(`holding ${i + 1} asks a larger balance than holding ${k + 1} of the same token and does not pay less: it can never apply`);
      if (i < k && BigInt(hs[i].minBalance) === BigInt(hs[k].minBalance)) warnings.push(`holdings ${i + 1} and ${k + 1} are the same token and balance: only the lower fee applies`);
    } catch { /* reported above */ }
  }
  const reg = s.accountRegistry ?? ZERO, impl = s.accountImplementation ?? ZERO;
  if (!isAddress(reg) || !isAddress(impl)) errors.push('accountRegistry and accountImplementation must be addresses (zero for none)');
  else if (isZero(reg) !== isZero(impl)) errors.push('accountRegistry and accountImplementation go together: set both or neither');
  const rs = Array.isArray(s.trustedRouters) ? s.trustedRouters : [];
  rs.forEach((r, i) => { if (!isAddress(r) || isZero(r)) errors.push(`trusted router ${i + 1} must be a contract address`); });
  const total = rs.length + (s.deployRouter ? 1 : 0);
  if (total > MAX_TRUSTED_ROUTERS) errors.push(`at most ${MAX_TRUSTED_ROUTERS} trusted routers (${total} with the one to deploy)`);
  if (total === 0) warnings.push('no trusted router: only an address that calls the PoolManager itself can earn a holding\'s fee');
  if (rs.length) warnings.push('a trusted router is believed about who is swapping, for good: list only routers whose code you have read');
  return { errors, warnings };
}

/** The file script/DeployHolderFeeHook.s.sol reads (HOOK_CONFIG). Throws if the settings have an error. */
export function toConfigJson(s) {
  const { errors } = validateSettings(s);
  if (errors.length) throw new Error(errors.join('; '));
  return {
    poolManager: s.poolManager,
    baseFee: s.baseFee,
    holdingTokens: s.holdings.map((h) => h.token),
    holdingMins: s.holdings.map((h) => BigInt(h.minBalance).toString()),
    holdingFees: s.holdings.map((h) => h.fee),
    accountRegistry: s.accountRegistry ?? ZERO,
    accountImplementation: s.accountImplementation ?? ZERO,
    trustedRouters: s.trustedRouters ?? [],
    deployRouter: !!s.deployRouter,
  };
}

/** The reverse of toConfigJson. */
export function fromConfigJson(c) {
  return {
    poolManager: c.poolManager, baseFee: c.baseFee,
    holdings: (c.holdingTokens || []).map((token, i) => ({ token, minBalance: String(c.holdingMins[i]), fee: c.holdingFees[i] })),
    accountRegistry: c.accountRegistry ?? ZERO, accountImplementation: c.accountImplementation ?? ZERO,
    trustedRouters: c.trustedRouters ?? [], deployRouter: !!c.deployRouter,
  };
}

/** The fee an address pays given its balance of each holding's token: the lowest fee among the holdings met. */
export function feeFor(s, balances) {
  let fee = s.baseFee;
  s.holdings.forEach((h, i) => { if (BigInt(balances[i] ?? 0) >= BigInt(h.minBalance) && h.fee < fee) fee = h.fee; });
  return fee;
}

/** Whether an address can be a hook with this module's permissions. */
export const hasHookFlags = (address) => isAddress(address) && (Number(BigInt(address) & 0x3fffn) === HOOK_FLAGS);

// ── reading a deployed hook (eth_call data and answers, no library) ──
const word = (hex, i) => hex.slice(2 + 64 * i, 2 + 64 * (i + 1));
export const callData = (name, arg) => SELECTORS[name] + (arg === undefined ? '' : (isAddress(arg) ? arg.slice(2).toLowerCase() : BigInt(arg).toString(16)).padStart(64, '0'));
export const decodeUint = (hex) => BigInt('0x' + (word(hex, 0) || '0'));
export const decodeAddress = (hex) => '0x' + word(hex, 0).slice(24);
export const decodeHolding = (hex) => ({ token: '0x' + word(hex, 0).slice(24), minBalance: BigInt('0x' + word(hex, 1)).toString(), fee: Number(BigInt('0x' + word(hex, 2))) });

/**
 * Read every setting of a deployed HolderFeeHook. `call(data)` performs eth_call on the hook and returns hex.
 * The answer has the shape validateSettings takes (deployRouter false: routers are listed as deployed).
 */
export async function readHook(call) {
  const baseFee = Number(decodeUint(await call(callData('baseFee'))));
  let n;
  try { n = Number(decodeUint(await call(callData('holdingCount')))); } catch { throw new Error('this contract has a base fee but no list of holdings: it is not a HolderFeeHook (the older AgentHolderFeeHook is not read here)'); }
  if (n < 1 || n > MAX_HOLDINGS) throw new Error(`not a HolderFeeHook: holdingCount is ${n}`);
  const holdings = [];
  for (let i = 0; i < n; i++) holdings.push(decodeHolding(await call(callData('holding', i))));
  const routers = [];
  for (const r of ['trustedRouter0', 'trustedRouter1', 'trustedRouter2']) { const a = decodeAddress(await call(callData(r))); if (!isZero(a)) routers.push(a); }
  return {
    poolManager: decodeAddress(await call(callData('poolManager'))), baseFee, holdings,
    accountRegistry: decodeAddress(await call(callData('accountRegistry'))),
    accountImplementation: decodeAddress(await call(callData('accountImplementation'))),
    trustedRouters: routers, deployRouter: false,
  };
}
