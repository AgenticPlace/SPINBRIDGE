#!/usr/bin/env node
// selftest.mjs: hook-logic.mjs held to the contract's ABI and to the constructor's rules. No network.
import { readFileSync } from 'fs';
import { dirname, resolve } from 'path';
import { fileURLToPath } from 'url';
import { Interface, AbiCoder } from '../../../../relayer/ethers.mjs';
import * as L from './hook-logic.mjs';

const here = dirname(fileURLToPath(import.meta.url));
let pass = 0, fail = 0;
const ok = (c, name) => { if (c) { pass++; console.log(`  ok   ${name}`); } else { fail++; console.log(`  FAIL ${name}`); } };

const abi = JSON.parse(readFileSync(resolve(here, 'abi/HolderFeeHook.json'), 'utf8'));
const iface = new Interface(abi);
for (const [name, sel] of Object.entries(L.SELECTORS)) ok(iface.getFunction(name)?.selector === sel, `selector ${name}`);

const T = '0x00000000000000000000000000000000000000AA', U = '0x00000000000000000000000000000000000000bb', PM = L.POOL_MANAGERS[1301].poolManager;
const good = () => ({ poolManager: PM, baseFee: 1618, holdings: [{ token: T, minBalance: '1000000000000000000', fee: 1000 }, { token: T, minBalance: '1000000000000000000000', fee: 618 }], accountRegistry: L.ZERO, accountImplementation: L.ZERO, trustedRouters: [], deployRouter: true });
const errs = (f) => { const s = good(); f(s); return L.validateSettings(s).errors; };

ok(L.validateSettings(good()).errors.length === 0 && L.validateSettings(good()).warnings.length === 0, 'the golden ladder is clean');
ok(errs((s) => { s.baseFee = 1_000_001; }).some((e) => /baseFee/.test(e)), 'base fee above 100% refused');
ok(errs((s) => { s.holdings = []; }).some((e) => /at least one/.test(e)), 'no holdings refused');
ok(errs((s) => { s.holdings = Array(5).fill(s.holdings[0]); }).some((e) => /at most 4/.test(e)), 'five holdings refused');
ok(errs((s) => { s.holdings[0].token = L.ZERO; }).some((e) => /holding 1: token/.test(e)), 'zero token refused');
ok(errs((s) => { s.holdings[1].minBalance = '0'; }).some((e) => /holding 2: least balance must be 1/.test(e)), 'zero least balance refused');
ok(errs((s) => { s.holdings[0].fee = 1619; }).some((e) => /above the base fee/.test(e)), 'fee above base refused');
ok(errs((s) => { s.accountRegistry = U; }).some((e) => /go together/.test(e)), 'half an account path refused');
ok(errs((s) => { s.trustedRouters = [U, U, U]; }).some((e) => /at most 3/.test(e)), 'three routers plus one to deploy refused');
ok(errs((s) => { s.trustedRouters = [L.ZERO]; }).some((e) => /trusted router 1/.test(e)), 'zero router refused');
ok(errs((s) => { s.holdings[0].minBalance = '1.5'; }).some((e) => /whole number/.test(e)), 'a fractional base unit refused');
{
  const s = good(); s.holdings[1].fee = 1000;
  ok(L.validateSettings(s).warnings.some((w) => /can never apply/.test(w)), 'a rung that pays no less is flagged');
  const d = good(); d.holdings[0].minBalance = '1';
  ok(L.validateSettings(d).warnings.some((w) => /dust/.test(w)), 'a 1-unit holding is flagged');
  const n = good(); n.deployRouter = false;
  ok(L.validateSettings(n).warnings.some((w) => /no trusted router/.test(w)), 'no router is flagged');
}
{ // the file the deploy script reads, and back
  const c = L.toConfigJson(good());
  ok(c.holdingMins[1] === '1000000000000000000000' && c.holdingFees[0] === 1000 && c.deployRouter === true, 'config file shape');
  ok(JSON.stringify(L.toConfigJson(L.fromConfigJson(c))) === JSON.stringify(c), 'config file round trip');
  let threw = false; try { L.toConfigJson({ ...good(), holdings: [] }); } catch { threw = true; }
  ok(threw, 'no config file from settings with an error');
  const ex = JSON.parse(readFileSync(resolve(here, '../config/example.json'), 'utf8'));
  ok(L.validateSettings(L.fromConfigJson(ex)).errors.length === 0, 'config/example.json passes');
}
{ // fee choice mirrors feeForSwapper
  const s = good();
  ok(L.feeFor(s, [0n, 0n]) === 1618 && L.feeFor(s, [10n ** 18n, 10n ** 18n]) === 1000 && L.feeFor(s, [10n ** 21n, 10n ** 21n]) === 618, 'lowest fee among the holdings met');
  ok(L.pipsToPercent(1618) === '0.1618%' && L.pipsToPercent(618) === '0.0618%' && L.pipsToPercent(3000) === '0.3%' && L.pipsToPercent(1_000_000) === '100%' && L.pipsToPercent(0) === '0%', 'pips as a percentage');
  ok(L.toBaseUnits('1.5', 18) === 1500000000000000000n && L.toBaseUnits('1', 0) === 1n, 'whole tokens to base units');
  let threw = false; try { L.toBaseUnits('1.23', 1); } catch { threw = true; } ok(threw, 'too many decimal places refused');
  ok(L.hasHookFlags('0x233A6D2917b136143eFfC3124A0417fC1c805080') && !L.hasHookFlags(PM), 'hook address flags (0x1080)');
}
{ // reading a hook: answers encoded by ethers, decoded by the logic
  const s = good(); s.deployRouter = false; s.trustedRouters = [U];
  const coder = AbiCoder.defaultAbiCoder();
  const call = async (data) => {
    const f = iface.getFunction(data.slice(0, 10));
    if (f.name === 'holding') { const [i] = iface.decodeFunctionData(f, data); const h = s.holdings[Number(i)]; return coder.encode(['address', 'uint256', 'uint24'], [h.token, h.minBalance, h.fee]); }
    const v = { baseFee: s.baseFee, holdingCount: s.holdings.length, poolManager: s.poolManager, accountRegistry: L.ZERO, accountImplementation: L.ZERO, trustedRouter0: U, trustedRouter1: L.ZERO, trustedRouter2: L.ZERO }[f.name];
    return iface.encodeFunctionResult(f, [v]);
  };
  const r = await L.readHook(call);
  ok(r.baseFee === 1618 && r.holdings.length === 2 && r.holdings[1].minBalance === '1000000000000000000000' && r.holdings[1].fee === 618, 'reads fees and holdings');
  ok(r.holdings[0].token.toLowerCase() === T.toLowerCase() && r.trustedRouters.length === 1 && r.poolManager.toLowerCase() === PM.toLowerCase(), 'reads addresses');
  ok(L.validateSettings(r).errors.length === 0, 'what was read passes the same checks');
  ok(L.callData('feeForSwapper', T) === iface.encodeFunctionData('feeForSwapper', [T]), 'call data matches the ABI');
}
{ // the older hook answers baseFee and nothing else this module asks
  let msg = ''; try { await L.readHook(async (d) => { if (d.startsWith(L.SELECTORS.baseFee)) return '0x' + (1618).toString(16).padStart(64, '0'); throw new Error('execution reverted'); }); } catch (e) { msg = e.message; }
  ok(/not a HolderFeeHook/.test(msg), 'an older hook is named as such, not as a bare revert');
}
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
