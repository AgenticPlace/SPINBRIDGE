"""spinbridge/logic.py — PURE quote/status logic. Semantically identical to sdk/js/quote-logic.mjs."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from spinbridge.abi import is_zero, same_addr

REASONS = {
    "UNKNOWN_PEER": "unknown-peer",
    "PEER_MISMATCH": "peer-mismatch",
    "UNKNOWN_ROUTE": "unknown-route",
    "ZERO_AMOUNT": "zero-amount",
    "SRC_PAUSED": "src-paused",
    "DST_PAUSED": "dst-paused",
    "SRC_BURN_LIMIT": "src-burn-limit",
    "DST_MINT_LIMIT": "dst-mint-limit",
    "NO_LOCKBOX": "no-lockbox",
}


@dataclass
class QuoteMath:
    fee: int
    net: int
    fee_bps: int
    deliverable: bool
    reasons: list[str] = field(default_factory=list)


def quote_math(r: dict[str, Any]) -> QuoteMath:
    amount = int(r.get("amount") or 0)
    fee = int(r.get("fee") or 0)
    net = amount - fee if amount > fee else 0
    reasons: list[str] = []
    if amount == 0:
        reasons.append(REASONS["ZERO_AMOUNT"])
    if is_zero(r.get("srcPeer")):
        reasons.append(REASONS["UNKNOWN_PEER"])
    elif not same_addr(r.get("srcPeer"), r.get("dstBridge")):
        reasons.append(REASONS["PEER_MISMATCH"])
    if not is_zero(r.get("srcPeer")) and not same_addr(r.get("dstPeer"), r.get("srcBridge")):
        reasons.append(REASONS["PEER_MISMATCH"])
    if is_zero(r.get("srcRoute")):
        reasons.append(REASONS["UNKNOWN_ROUTE"])
    elif not same_addr(r.get("dstRoute"), r.get("srcToken")):
        reasons.append(REASONS["UNKNOWN_ROUTE"])
    if r.get("srcPaused"):
        reasons.append(REASONS["SRC_PAUSED"])
    if r.get("dstPaused"):
        reasons.append(REASONS["DST_PAUSED"])
    if r.get("srcBurnLimit") is not None and net > int(r["srcBurnLimit"]):
        reasons.append(REASONS["SRC_BURN_LIMIT"])
    if r.get("dstMintLimit") is not None and net > int(r["dstMintLimit"]):
        reasons.append(REASONS["DST_MINT_LIMIT"])
    if r.get("canonical") and is_zero(r.get("lockbox")):
        reasons.append(REASONS["NO_LOCKBOX"])
    uniq = list(dict.fromkeys(reasons))
    return QuoteMath(fee=fee, net=net, fee_bps=int(r.get("feeBps") or 0), deliverable=not uniq, reasons=uniq)


def eta_seconds(*, src_confirmations: int = 0, src_block_time: int = 12, dst_block_time: int = 12, poll_seconds: int = 2) -> int:
    """A documented ESTIMATE from the relayer's cadence, not a promise."""
    return int(src_confirmations) * int(src_block_time) + 2 * int(poll_seconds) + int(dst_block_time)


def status_of(*, sent: bool, delivered: bool, attestations: int | None = None, threshold: int | None = None) -> str:
    if delivered:
        return "delivered"
    if not sent:
        return "unknown"
    if attestations is not None and threshold is not None and attestations >= threshold:
        return "attested"
    return "sent"
