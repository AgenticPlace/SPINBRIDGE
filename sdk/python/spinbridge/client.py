"""spinbridge/client.py — SpinBridgeClient: quote / build_send (unsigned) / status / wait_delivered.

Never signs, never holds a key. Every on-chain read is an `eth_call`; the transfer itself is returned as
unsigned {to, data, value, chainId} for the caller's signer (parsec wallet, vault signer, ethers…).
"""

from __future__ import annotations

import json
import os
import time
from dataclasses import dataclass, field
from typing import Any, Callable

import httpx

from spinbridge import abi
from spinbridge.abi import SEL, TOPIC_DELIVERED, TOPIC_SENT, ZERO, decode_sent_log, is_zero
from spinbridge.logic import REASONS, eta_seconds, quote_math, status_of
from spinbridge.rpc import JsonRpc


@dataclass
class Route:
    src_chain_id: int
    dst_chain_id: int
    src_bridge: str
    dst_bridge: str
    src_token: str
    dst_token: str | None
    lockbox: str | None
    attester_epoch: int
    threshold: int


@dataclass
class Quote:
    net: int
    deliverable: bool
    reasons: list[str]
    src_burn_limit_now: int | None
    dst_mint_limit_now: int | None
    src_paused: bool
    dst_paused: bool
    eta_seconds: int
    route: Route
    decimals: int


@dataclass
class SendPlan:
    approve_tx: dict[str, Any] | None
    send_tx: dict[str, Any]
    spender: str
    spend_token: str


@dataclass
class Status:
    op_id: str
    src_chain_id: int
    sent: dict[str, Any] | None
    delivered: bool
    delivered_tx: str | None
    attestations: dict[str, Any] | None
    deliverable_now: bool
    reasons: list[str] = field(default_factory=list)
    state: str = "unknown"


class SpinBridgeClient:
    """chains: {chainId: {rpc, bridge, tokens?: {SYMBOL: address}, confirmations?: 0, blockTimeSeconds?: 12}}"""

    def __init__(self, chains: dict[int, dict[str, Any]], *, poll_seconds: int = 2, attestation_pool: str | None = None, http: httpx.Client | None = None) -> None:
        self.chains: dict[int, dict[str, Any]] = {}
        for cid, c in chains.items():
            cid = int(cid)
            self.chains[cid] = {**c, "chainId": cid, "bridge": c["bridge"].lower(), "rpcc": JsonRpc(c["rpc"], http=http)}
        self.poll_seconds = poll_seconds
        self.attestation_pool = attestation_pool

    # --- helpers ------------------------------------------------------------------------------------
    def chain(self, cid: int) -> dict[str, Any]:
        c = self.chains.get(int(cid))
        if not c:
            raise KeyError(f"chain {cid} not configured")
        return c

    def resolve_token(self, cid: int, token: str) -> str:
        if token.startswith("0x") and len(token) == 42:
            return token.lower()
        t = (self.chain(cid).get("tokens") or {}).get(token)
        if not t:
            raise KeyError(f"token {token} not configured on chain {cid}")
        return t.lower()

    def _bridge_call(self, c: dict[str, Any], sig: str, *args: Any) -> str:
        return c["rpcc"].eth_call(c["bridge"], abi.encode(sig, *args))

    def _tok_call(self, c: dict[str, Any], token: str, sig: str, *args: Any) -> str:
        return c["rpcc"].eth_call(token, abi.encode(sig, *args))

    def op_id(self, src_chain_id: int, src_bridge: str, nonce: int) -> str:
        c = self.chain(src_chain_id)
        return abi.dec_bytes32(self._bridge_call(c, "opIdOf(uint256,address,uint256)", src_chain_id, src_bridge, nonce))

    # --- quote --------------------------------------------------------------------------------------
    def quote(self, src_chain_id: int, dst_chain_id: int, token: str, amount: int, *, canonical: bool = False) -> Quote:
        src, dst = self.chain(src_chain_id), self.chain(dst_chain_id)
        src_token = self.resolve_token(src_chain_id, token)
        amount = int(amount)
        src_peer = abi.dec_addr(self._bridge_call(src, "peers(uint256)", dst_chain_id))
        src_route = abi.dec_addr(self._bridge_call(src, "routes(address,uint256)", src_token, dst_chain_id))
        src_paused = abi.dec_bool(self._bridge_call(src, "paused()"))
        lockbox = abi.dec_addr(self._bridge_call(src, "lockboxOf(address)", src_token))
        try:
            src_burn_limit: int | None = abi.dec_uint(self._tok_call(src, src_token, "burningCurrentLimitOf(address)", src["bridge"]))
        except Exception:
            src_burn_limit = None
        try:
            decimals = abi.dec_uint(self._tok_call(src, src_token, "decimals()"))
        except Exception:
            decimals = 18
        dst_peer, dst_route, dst_paused, dst_mint_limit, epoch, threshold = ZERO, ZERO, False, None, 0, 0
        dst_token = None if is_zero(src_route) else src_route
        if dst_token:
            dst_peer = abi.dec_addr(self._bridge_call(dst, "peers(uint256)", src_chain_id))
            dst_route = abi.dec_addr(self._bridge_call(dst, "routes(address,uint256)", dst_token, src_chain_id))
            dst_paused = abi.dec_bool(self._bridge_call(dst, "paused()"))
            epoch = abi.dec_uint(self._bridge_call(dst, "attesterEpoch()"))
            threshold = abi.dec_uint(self._bridge_call(dst, "threshold()"))
            try:
                dst_mint_limit = abi.dec_uint(self._tok_call(dst, dst_token, "mintingCurrentLimitOf(address)", dst["bridge"]))
            except Exception:
                dst_mint_limit = None
        qm = quote_math({
            "amount": amount, "srcPeer": src_peer, "dstPeer": dst_peer, "srcBridge": src["bridge"], "dstBridge": dst["bridge"],
            "srcRoute": src_route, "dstRoute": dst_route, "srcToken": src_token, "srcPaused": src_paused, "dstPaused": dst_paused,
            "srcBurnLimit": src_burn_limit, "dstMintLimit": dst_mint_limit, "canonical": canonical, "lockbox": lockbox,
        })
        return Quote(
            net=qm.net, deliverable=qm.deliverable, reasons=qm.reasons,
            src_burn_limit_now=src_burn_limit, dst_mint_limit_now=dst_mint_limit, src_paused=src_paused, dst_paused=dst_paused,
            eta_seconds=eta_seconds(src_confirmations=int(src.get("confirmations", 0)), src_block_time=int(src.get("blockTimeSeconds", 12)), dst_block_time=int(dst.get("blockTimeSeconds", 12)), poll_seconds=self.poll_seconds),
            route=Route(int(src_chain_id), int(dst_chain_id), src["bridge"], dst["bridge"], src_token, dst_token, None if is_zero(lockbox) else lockbox, int(epoch), int(threshold)),
            decimals=int(decimals),
        )

    # --- build (unsigned) ---------------------------------------------------------------------------
    def build_send(self, src_chain_id: int, dst_chain_id: int, token: str, amount: int, recipient: str, sender: str, *, canonical: bool = False, payload_hash: str | None = None) -> SendPlan:
        """`payload_hash` (bytes32 hex) binds an arrival order (e.g. SPINTRADE's SpinArrival swap) into the signed
        message; the bridge only carries it. None or zero = a plain transfer."""
        src = self.chain(src_chain_id)
        x_token = self.resolve_token(src_chain_id, token)
        amount = int(amount)
        spend_token = x_token
        if canonical:
            lockbox = abi.dec_addr(self._bridge_call(src, "lockboxOf(address)", x_token))
            if is_zero(lockbox):
                raise ValueError(REASONS["NO_LOCKBOX"])
            spend_token = abi.dec_addr(src["rpcc"].eth_call(lockbox, abi.encode("ERC20()")))
        allowance = abi.dec_uint(self._tok_call(src, spend_token, "allowance(address,address)", sender, src["bridge"]))
        approve_tx = None
        if allowance < amount:
            approve_tx = {"to": spend_token, "data": abi.encode("approve(address,uint256)", src["bridge"], amount), "value": "0x0", "chainId": src["chainId"]}
        with_payload = payload_hash is not None and int(payload_hash, 16) != 0
        sig = ("sendCanonical" if canonical else "send") + ("WithPayload(address,uint256,uint256,address,bytes32)" if with_payload else "(address,uint256,uint256,address)")
        args = (x_token, amount, int(dst_chain_id), recipient) + ((payload_hash,) if with_payload else ())
        send_tx = {"to": src["bridge"], "data": abi.encode(sig, *args), "value": "0x0", "chainId": src["chainId"]}
        return SendPlan(approve_tx=approve_tx, send_tx=send_tx, spender=src["bridge"], spend_token=spend_token)

    # --- status -------------------------------------------------------------------------------------
    def status(self, op_id: str, src_chain_id: int, *, from_block: int = 0) -> Status:
        src = self.chain(src_chain_id)
        logs = src["rpcc"].get_logs(src["bridge"], [TOPIC_SENT, op_id.lower()], from_block)
        out = Status(op_id=op_id.lower(), src_chain_id=int(src_chain_id), sent=None, delivered=False, delivered_tx=None, attestations=None, deliverable_now=False)
        if not logs:
            return out
        lg = logs[0]
        dec = decode_sent_log(lg["topics"], lg["data"])
        message = dec["message"]
        out.sent = {"tx": lg.get("transactionHash"), "block": int(lg.get("blockNumber", "0x0"), 16) if isinstance(lg.get("blockNumber"), str) else lg.get("blockNumber"), "message": message}
        dst = self.chains.get(int(message["dstChainId"]))
        if not dst:
            out.reasons = ["destination-not-configured"]
            out.state = status_of(sent=True, delivered=False)
            return out
        out.delivered = abi.dec_bool(self._bridge_call(dst, "delivered(bytes32)", op_id))
        threshold = abi.dec_uint(self._bridge_call(dst, "threshold()"))
        epoch = abi.dec_uint(self._bridge_call(dst, "attesterEpoch()"))
        if out.delivered:
            try:
                dl = dst["rpcc"].get_logs(dst["bridge"], [TOPIC_DELIVERED, op_id.lower()], 0)
                out.delivered_tx = dl[0].get("transactionHash") if dl else None
            except Exception:
                out.delivered_tx = None
        if self.attestation_pool and os.path.exists(self.attestation_pool):
            with open(self.attestation_pool, "r", encoding="utf-8") as fh:
                st = json.load(fh)
            pool = (st.get("attestations") or {}).get(op_id.lower()) or (st.get("attestations") or {}).get(op_id)
            if pool:
                out.attestations = {"count": len(pool.get("sigs") or {}), "epoch": pool.get("epoch"), "threshold": threshold, "currentEpoch": epoch}
        try:
            q = self.quote(int(message["srcChainId"]), int(message["dstChainId"]), message["srcToken"], int(message["amount"]))
            reasons = [r for r in q.reasons if r != REASONS["SRC_BURN_LIMIT"]]  # already burned at source
        except Exception:
            reasons = []
        out.reasons = reasons
        out.deliverable_now = (not out.delivered) and not reasons
        out.state = status_of(sent=True, delivered=out.delivered, attestations=(out.attestations or {}).get("count"), threshold=threshold)
        return out

    def wait_delivered(self, op_id: str, src_chain_id: int, *, timeout_s: float = 60.0, poll_s: float = 1.0, sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.time) -> Status:
        t0 = clock()
        while True:
            st = self.status(op_id, src_chain_id)
            if st.delivered or clock() - t0 > timeout_s:
                return st
            sleep(poll_s)
