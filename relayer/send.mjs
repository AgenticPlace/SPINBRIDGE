/*
 * send.mjs — send a delivery and see it mined: the node's fees, a wait of ~6 blocks (petrolstation block time), then a
 * same-nonce replacement at +15% — never past the chain's maxGasGwei — up to `bumps` times. Any version mined, or the
 * nonce consumed, ends it. If nothing lands in this pass it returns the pending state, so the next pass RESUMES the
 * same nonce instead of sending a second, competing delivery. Policy in relay-logic.mjs.
 */
import { relayWindowMs, bumpFees, capFees, withHeadroom } from './relay-logic.mjs';

const big = (o) => Object.fromEntries(Object.entries(o || {}).map(([k, v]) => [k, BigInt(v)]));
const str = (o) => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, v.toString()]));

/**
 * @param signer   ethers Wallet connected to the destination provider
 * @param tx       {to, data}
 * @param o        {blockTimeS?, maxGasGwei?, bumps?, windowMs?, pollMs?, resume?: {nonce, hashes, fees}, log?}
 * @returns {{mined: true, hash, status, blockNumber, replacements} | {mined: false, pending: {nonce, hashes, fees}}}
 */
export async function sendUntilMined(signer, tx, o = {}) {
  const log = o.log || (() => {});
  const p = signer.provider;
  let nonce, hashes, fees;
  if (o.resume) {
    ({ nonce } = o.resume);
    hashes = [...o.resume.hashes];
    fees = big(o.resume.fees);
    log(`resuming nonce ${nonce} (${hashes.length} version(s) sent)`);
  } else {
    const fd = await p.getFeeData();
    fees = fd.maxFeePerGas != null ? { maxFeePerGas: fd.maxFeePerGas, maxPriorityFeePerGas: fd.maxPriorityFeePerGas ?? 0n } : { gasPrice: fd.gasPrice };
    fees = capFees(fees, o.maxGasGwei).fees;
    nonce = await p.getTransactionCount(signer.address, 'pending');
    hashes = [];
  }
  const windowMs = o.windowMs ?? relayWindowMs(o.blockTimeS);
  // never the bare estimate: rate-limit timestamps make execution gas move between seconds (relay-logic GAS_HEADROOM_BPS)
  const gasLimit = o.gasLimit ?? withHeadroom(await p.estimateGas({ ...tx, from: signer.address }));
  for (let i = 0; i <= (o.bumps ?? 4); i++) {
    if (!(o.resume && i === 0)) {
      try {
        const sent = await signer.sendTransaction({ ...tx, nonce, gasLimit, ...fees });
        hashes.push(sent.hash);
        log(`sent ${sent.hash} nonce ${nonce}${hashes.length > 1 ? ` (replacement ${hashes.length - 1})` : ''}`);
      } catch (e) {
        const m = String(e.shortMessage || e.message);
        if (!/underpriced|replacement|already known|nonce (too low|has already been used)/i.test(m)) throw e;
        log(`not accepted (${m.slice(0, 70)})`);
      }
    }
    const minedOne = async () => {
      for (const h of hashes) {
        const rc = await p.getTransactionReceipt(h).catch(() => null);
        if (rc) return { mined: true, hash: h, status: rc.status, blockNumber: rc.blockNumber, replacements: hashes.length - 1 };
      }
      return null;
    };
    const until = Date.now() + windowMs;
    while (Date.now() < until) {
      const m = await minedOne();
      if (m) return m;
      // the nonce is used: ours if one of our versions has a receipt now (the block can land between the two reads)
      if ((await p.getTransactionCount(signer.address, 'latest')) > nonce) return (await minedOne()) ?? { mined: false, consumed: true, pending: null };
      await new Promise((r) => setTimeout(r, o.pollMs ?? 1000));
    }
    const next = capFees(bumpFees(fees), o.maxGasGwei);
    if (JSON.stringify(str(next.fees)) === JSON.stringify(str(fees))) { log(`at the cap (${o.maxGasGwei} gwei): waiting, not raising`); break; }
    fees = next.fees;
  }
  return { mined: false, pending: { nonce, hashes, fees: str(fees) } };
}
