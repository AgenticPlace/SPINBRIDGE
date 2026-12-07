// sdk/js/spinbridge.mjs — SpinBridgeClient (ethers v6): quote / build (unsigned) / send / status / wait.
// Read-heavy by design; the only signing path is `send()` when YOU pass a signer. Nothing here holds a key.
import { readFileSync, existsSync } from 'fs';
import { resolve } from 'path';
import ethers, { JsonRpcProvider, Contract, Interface, getAddress, ZeroAddress } from '../../relayer/ethers.mjs';
import { BRIDGE_ABI, XERC20_ABI, LOCKBOX_ABI } from './abi.mjs';
import { quoteMath, etaSeconds, statusOf, REASONS } from './quote-logic.mjs';

const { hexlify, dataLength } = ethers;
const ZERO_HASH = ethers.ZeroHash;

export { REASONS };
const bridgeIface = new Interface(BRIDGE_ABI);
const erc20Iface = new Interface(XERC20_ABI);

/**
 * chains: { [chainId]: { rpc, bridge, tokens?: {SYMBOL: address}, name?, confirmations?: 0, blockTimeSeconds?: 12 } }
 * opts:   { pollSeconds = 2, attestationPool?: path to the relayer state.json (optional; enriches status()) }
 */
export class SpinBridgeClient {
  constructor(chains, opts = {}) {
    this.chains = new Map();
    for (const [id, c] of Object.entries(chains)) {
      const chainId = Number(id);
      const provider = c.provider || new JsonRpcProvider(c.rpc, chainId, { staticNetwork: true, cacheTimeout: -1 });
      this.chains.set(chainId, { chainId, ...c, provider, bridge: new Contract(getAddress(c.bridge), BRIDGE_ABI, provider) });
    }
    this.pollSeconds = opts.pollSeconds ?? 2;
    this.attestationPool = opts.attestationPool || null;
  }

  static fromDeployments(dir, rpcs) {
    const chains = {};
    for (const [id, rpc] of Object.entries(rpcs)) {
      const p = resolve(dir, `${id}.json`);
      if (!existsSync(p)) throw new Error(`no deployment record ${p}`);
      const d = JSON.parse(readFileSync(p, 'utf8'));
      chains[id] = { rpc, bridge: d.bridge, tokens: { [d.tokenSymbol]: d.token }, canonical: d.canonical, lockbox: d.lockbox, decimals: Number(d.tokenDecimals ?? 18) };
    }
    return new SpinBridgeClient(chains);
  }

  chain(id) {
    const c = this.chains.get(Number(id));
    if (!c) throw new Error(`chain ${id} not configured`);
    return c;
  }

  resolveToken(chainId, token) {
    if (typeof token === 'string' && token.startsWith('0x')) return getAddress(token);
    const t = this.chain(chainId).tokens?.[token];
    if (!t) throw new Error(`token ${token} not configured on chain ${chainId}`);
    return getAddress(t);
  }

  /** quote — everything the destination will check, read from BOTH chains, plus limits/eta. No bridge fee: net = amount. */
  async quote(srcChainId, dstChainId, token, amount, { canonical = false } = {}) {
    const src = this.chain(srcChainId), dst = this.chain(dstChainId);
    const srcToken = this.resolveToken(srcChainId, token);
    const amt = BigInt(amount);
    const [srcPeer, srcRoute, srcPaused, lockbox] = await Promise.all([
      src.bridge.peers(dstChainId), src.bridge.routes(srcToken, dstChainId), src.bridge.paused(), src.bridge.lockboxOf(srcToken),
    ]);
    const srcTok = new Contract(srcToken, XERC20_ABI, src.provider);
    const [srcBurnLimit, decimals] = await Promise.all([srcTok.burningCurrentLimitOf(src.bridge.target).catch(() => undefined), srcTok.decimals().catch(() => 18)]);
    let dstPeer = ZeroAddress, dstRoute = ZeroAddress, dstPaused = false, dstMintLimit, epoch = 0n, threshold = 0n;
    const dstToken = srcRoute && getAddress(srcRoute) !== ZeroAddress ? getAddress(srcRoute) : null;
    if (dstToken) {
      [dstPeer, dstRoute, dstPaused, epoch, threshold] = await Promise.all([
        dst.bridge.peers(srcChainId), dst.bridge.routes(dstToken, srcChainId), dst.bridge.paused(), dst.bridge.attesterEpoch(), dst.bridge.threshold(),
      ]);
      dstMintLimit = await new Contract(dstToken, XERC20_ABI, dst.provider).mintingCurrentLimitOf(dst.bridge.target).catch(() => undefined);
    }
    const q = quoteMath({
      amount: amt, srcPeer, dstPeer, srcBridge: src.bridge.target, dstBridge: dst.bridge.target,
      srcRoute, dstRoute, srcToken, srcPaused, dstPaused, srcBurnLimit, dstMintLimit, canonical, lockbox,
    });
    return {
      ...q,
      srcBurnLimitNow: srcBurnLimit, dstMintLimitNow: dstMintLimit, srcPaused, dstPaused,
      etaSeconds: etaSeconds({ srcConfirmations: src.confirmations ?? 0, srcBlockTime: src.blockTimeSeconds ?? 12, dstBlockTime: dst.blockTimeSeconds ?? 12, pollSeconds: this.pollSeconds }),
      route: { srcChainId: Number(srcChainId), dstChainId: Number(dstChainId), srcBridge: src.bridge.target, dstBridge: dst.bridge.target, srcToken, dstToken, lockbox: getAddress(lockbox) === ZeroAddress ? null : getAddress(lockbox), attesterEpoch: Number(epoch), threshold: Number(threshold) },
      decimals: Number(decimals),
    };
  }

  /** buildSend — unsigned {approveTx|null, sendTx, spender}. `sender` is who will sign. sendTx has no gasLimit: estimate
   *  it after the approval and add headroom (+25 %, as send() does) — never send the bare estimate (see send()). */
  /** `payloadHash` (bytes32, optional) binds an arrival order — e.g. SPINTRADE's SpinArrival swap — into the signed
   *  message; the bridge only carries it. Omit it (or pass zero) for a plain transfer. */
  async buildSend(srcChainId, dstChainId, token, amount, recipient, sender, { canonical = false, payloadHash = ZERO_HASH } = {}) {
    const src = this.chain(srcChainId);
    const xToken = this.resolveToken(srcChainId, token);
    const amt = BigInt(amount);
    let spendToken = xToken;
    if (canonical) {
      const lockbox = await src.bridge.lockboxOf(xToken);
      if (getAddress(lockbox) === ZeroAddress) throw new Error(REASONS.NO_LOCKBOX);
      spendToken = getAddress(await new Contract(lockbox, LOCKBOX_ABI, src.provider).ERC20());
    }
    const allowance = await new Contract(spendToken, XERC20_ABI, src.provider).allowance(sender, src.bridge.target);
    const approveTx = allowance < amt ? { to: spendToken, data: erc20Iface.encodeFunctionData('approve', [src.bridge.target, amt]), value: '0x0', chainId: src.chainId } : null;
    const args = [xToken, amt, BigInt(dstChainId), getAddress(recipient)];
    const withPayload = hexlify(payloadHash) !== ZERO_HASH;
    if (withPayload && dataLength(payloadHash) !== 32) throw new Error('payloadHash must be 32 bytes');
    const fn = (canonical ? 'sendCanonical' : 'send') + (withPayload ? 'WithPayload' : '');
    const data = bridgeIface.encodeFunctionData(fn, withPayload ? [...args, payloadHash] : args);
    return { approveTx, sendTx: { to: src.bridge.target, data, value: '0x0', chainId: src.chainId }, spender: src.bridge.target, spendToken };
  }

  /** send — approve-if-needed + send with YOUR signer; returns {opId, txHash, message}. */
  async send(signer, srcChainId, dstChainId, token, amount, recipient, { canonical = false, payloadHash = ZERO_HASH } = {}) {
    const src = this.chain(srcChainId);
    const s = signer.provider ? signer : signer.connect(src.provider);
    const plan = await this.buildSend(srcChainId, dstChainId, token, amount, recipient, await s.getAddress(), { canonical, payloadHash });
    if (plan.approveTx) await (await s.sendTransaction(plan.approveTx)).wait();
    // +25 % over the estimate (after the approval, so the estimate sees it): SpinXERC20's rate limits store
    // block.timestamp, so a bare estimate made one second before the block can run out of gas
    const est = await s.estimateGas({ ...plan.sendTx, from: await s.getAddress() });
    const rc = await (await s.sendTransaction({ ...plan.sendTx, gasLimit: (est * 12_500n + 9_999n) / 10_000n })).wait();
    const sent = rc.logs.map((l) => { try { return bridgeIface.parseLog(l); } catch { return null; } }).find((l) => l && l.name === 'Sent');
    if (!sent) throw new Error('Sent event not found in receipt');
    return { opId: sent.args.opId, txHash: rc.hash, block: rc.blockNumber, message: this._msg(sent.args.message) };
  }

  _msg(raw) {
    return { srcChainId: raw[0], srcBridge: raw[1], dstChainId: raw[2], dstBridge: raw[3], srcToken: raw[4], dstToken: raw[5], sender: raw[6], recipient: raw[7], amount: raw[8], nonce: raw[9], payloadHash: raw[10] };
  }

  /** status — Sent seen on src? attestations pooled? delivered on dst? deliverable now? */
  async status(opId, srcChainId, { fromBlock = 0 } = {}) {
    const src = this.chain(srcChainId);
    const logs = await src.bridge.queryFilter(src.bridge.filters.Sent(opId), fromBlock, 'latest');
    const sentLog = logs[0] || null;
    const message = sentLog ? this._msg(sentLog.args.message) : null;
    const out = { opId, srcChainId: Number(srcChainId), sent: sentLog ? { tx: sentLog.transactionHash, block: sentLog.blockNumber, message } : null, delivered: false, deliveredTx: null, attestations: null, deliverableNow: false, reasons: [], state: 'unknown' };
    if (!message) return out;
    const dst = this.chains.get(Number(message.dstChainId));
    if (!dst) { out.reasons.push('destination-not-configured'); out.state = statusOf(out); return out; }
    const [delivered, epoch, threshold] = await Promise.all([dst.bridge.delivered(opId), dst.bridge.attesterEpoch(), dst.bridge.threshold()]);
    out.delivered = delivered;
    if (delivered) {
      const dl = await dst.bridge.queryFilter(dst.bridge.filters.Delivered(opId), 0, 'latest').catch(() => []);
      out.deliveredTx = dl[0]?.transactionHash || null;
    }
    if (this.attestationPool && existsSync(this.attestationPool)) {
      const st = JSON.parse(readFileSync(this.attestationPool, 'utf8'));
      const pool = st.attestations?.[opId];
      if (pool) out.attestations = { count: Object.keys(pool.sigs || {}).length, epoch: pool.epoch, threshold: Number(threshold), currentEpoch: Number(epoch) };
    }
    const q = await this.quote(Number(message.srcChainId), Number(message.dstChainId), message.srcToken, message.amount).catch(() => null);
    out.deliverableNow = !delivered && !!q && q.reasons.filter((r) => r !== REASONS.SRC_BURN_LIMIT).length === 0;
    out.reasons = q ? q.reasons.filter((r) => r !== REASONS.SRC_BURN_LIMIT) : [];
    out.state = statusOf({ sent: !!sentLog, delivered, attestations: out.attestations?.count, threshold: Number(threshold) });
    return out;
  }

  async waitDelivered(opId, srcChainId, { timeoutMs = 60_000, pollMs = 1_000 } = {}) {
    const t0 = Date.now();
    for (;;) {
      const st = await this.status(opId, srcChainId);
      if (st.delivered) return st;
      if (Date.now() - t0 > timeoutMs) return st;
      await new Promise((r) => setTimeout(r, pollMs));
    }
  }
}

export { quoteMath, etaSeconds, statusOf };
export default SpinBridgeClient;
