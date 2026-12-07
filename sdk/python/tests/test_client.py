"""SpinBridgeClient against a fake JSON-RPC (httpx.MockTransport dispatching on selector). No network."""

from __future__ import annotations

import json

import httpx
import pytest

from spinbridge import SpinBridgeClient, chains_from_deployments
from spinbridge.abi import SEL, TOPIC_SENT, ZERO
from spinbridge.logic import REASONS

BR = "0x" + "b1" * 20      # bridge (same on both chains)
TOK = "0x" + "70" * 20     # token (same on both chains)
LB = "0x" + "1b" * 20
CANON = "0x" + "ca" * 20
ALICE = "0x" + "a1" * 20
BOB = "0x" + "b0" * 20
W = lambda v: "0x" + f"{int(v):064x}"  # noqa: E731
A = lambda a: "0x" + a[2:].rjust(64, "0")  # noqa: E731


class FakeChain:
    """Per-chain state the fake RPC answers from."""

    def __init__(self, chain_id, *, peer=BR, route=TOK, paused=False, burn_limit=10**21, mint_limit=10**21, lockbox=LB, delivered=False, allowance=0, sent_logs=None):
        self.chain_id = chain_id
        self.peer, self.route, self.paused, self.burn_limit, self.mint_limit, self.lockbox = peer, route, paused, burn_limit, mint_limit, lockbox
        self.delivered, self.allowance = delivered, allowance
        self.sent_logs = sent_logs or []
        self.calls = []

    def handle(self, body):
        m, p = body["method"], body["params"]
        self.calls.append(m)
        if m == "eth_chainId":
            return hex(self.chain_id)
        if m == "eth_getLogs":
            f = p[0]
            if f["topics"][0] == TOPIC_SENT:
                return [lg for lg in self.sent_logs if lg["topics"][1] == f["topics"][1]]
            return []
        if m != "eth_call":
            raise AssertionError(m)
        data = p[0]["data"]
        sel = data[:10]
        by = {v: k for k, v in SEL.items()}[sel]
        if by == "peers(uint256)": return A(self.peer)
        if by == "routes(address,uint256)": return A(self.route)
        if by == "paused()": return W(1 if self.paused else 0)
        if by == "lockboxOf(address)": return A(self.lockbox)
        if by == "burningCurrentLimitOf(address)": return W(self.burn_limit)
        if by == "mintingCurrentLimitOf(address)": return W(self.mint_limit)
        if by == "decimals()": return W(18)
        if by == "attesterEpoch()": return W(1)
        if by == "threshold()": return W(2)
        if by == "delivered(bytes32)": return W(1 if self.delivered else 0)
        if by == "ERC20()": return A(CANON)
        if by == "allowance(address,address)": return W(self.allowance)
        if by == "opIdOf(uint256,address,uint256)": return "0x" + "77" * 32
        raise AssertionError(by)


def _client(a: FakeChain, b: FakeChain, **kw):
    chains = {31337: a, 31338: b}

    def handler(req: httpx.Request) -> httpx.Response:
        body = json.loads(req.content)
        cid = int(req.url.host.split("chain")[1])
        return httpx.Response(200, json={"jsonrpc": "2.0", "id": body["id"], "result": chains[cid].handle(body)})

    http = httpx.Client(transport=httpx.MockTransport(handler))
    return SpinBridgeClient({31337: {"rpc": "http://chain31337", "bridge": BR, "tokens": {"xSCI": TOK}}, 31338: {"rpc": "http://chain31338", "bridge": BR, "tokens": {"xSCI": TOK}}}, http=http, **kw)


def test_quote_happy_path():
    c = _client(FakeChain(31337), FakeChain(31338))
    q = c.quote(31337, 31338, "xSCI", 10**18, canonical=True)
    assert q.deliverable and q.reasons == [] and q.net == 10**18
    assert q.route.dst_token == TOK and q.route.lockbox == LB and q.route.threshold == 2 and q.decimals == 18
    assert q.eta_seconds > 0 and q.src_burn_limit_now == 10**21 and q.dst_mint_limit_now == 10**21


@pytest.mark.parametrize(
    "a_kw, b_kw, canonical, reason",
    [
        ({"peer": ZERO}, {}, False, REASONS["UNKNOWN_PEER"]),
        ({}, {"peer": "0x" + "99" * 20}, False, REASONS["PEER_MISMATCH"]),
        ({"route": ZERO}, {}, False, REASONS["UNKNOWN_ROUTE"]),
        ({}, {"route": "0x" + "99" * 20}, False, REASONS["UNKNOWN_ROUTE"]),
        ({"paused": True}, {}, False, REASONS["SRC_PAUSED"]),
        ({}, {"paused": True}, False, REASONS["DST_PAUSED"]),
        ({"burn_limit": 1}, {}, False, REASONS["SRC_BURN_LIMIT"]),
        ({}, {"mint_limit": 1}, False, REASONS["DST_MINT_LIMIT"]),
        ({"lockbox": ZERO}, {}, True, REASONS["NO_LOCKBOX"]),
    ],
)
def test_quote_reasons(a_kw, b_kw, canonical, reason):
    c = _client(FakeChain(31337, **a_kw), FakeChain(31338, **b_kw))
    q = c.quote(31337, 31338, "xSCI", 10**18, canonical=canonical)
    assert not q.deliverable and reason in q.reasons


def test_quote_no_bridge_fee_amount_arrives_whole():
    q = _client(FakeChain(31337), FakeChain(31338)).quote(31337, 31338, TOK, 10_000)
    assert q.net == 10_000 and not hasattr(q, "fee") and not hasattr(q, "fee_bps")


def test_build_send_with_payload_hash():
    c = _client(FakeChain(31337), FakeChain(31338))
    h = "0x" + "ab" * 32
    plan = c.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE, payload_hash=h)
    assert plan.send_tx["data"].startswith(SEL["sendWithPayload(address,uint256,uint256,address,bytes32)"]) and plan.send_tx["data"].endswith("ab" * 32)
    plan2 = c.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE, canonical=True, payload_hash=h)
    assert plan2.send_tx["data"].startswith(SEL["sendCanonicalWithPayload(address,uint256,uint256,address,bytes32)"])
    plan0 = c.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE, payload_hash="0x" + "00" * 32)
    assert plan0.send_tx["data"].startswith(SEL["send(address,uint256,uint256,address)"]), "zero hash = plain transfer"


def test_build_send_approve_or_not_and_canonical():
    c = _client(FakeChain(31337, allowance=0), FakeChain(31338))
    plan = c.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE)
    assert plan.approve_tx and plan.approve_tx["to"] == TOK and plan.approve_tx["data"].startswith(SEL["approve(address,uint256)"])
    assert plan.send_tx["to"] == BR and plan.send_tx["data"].startswith(SEL["send(address,uint256,uint256,address)"]) and plan.send_tx["chainId"] == 31337
    c2 = _client(FakeChain(31337, allowance=10**30), FakeChain(31338))
    assert c2.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE).approve_tx is None
    plan3 = c.build_send(31337, 31338, "xSCI", 10**18, BOB, ALICE, canonical=True)
    assert plan3.spend_token == CANON and plan3.approve_tx["to"] == CANON and plan3.send_tx["data"].startswith(SEL["sendCanonical(address,uint256,uint256,address)"])
    with pytest.raises(ValueError, match="no-lockbox"):
        _client(FakeChain(31337, lockbox=ZERO), FakeChain(31338)).build_send(31337, 31338, "xSCI", 1, BOB, ALICE, canonical=True)


def _sent_log(op_id, amount=10**18, nonce=0):
    words = [W(31337)[2:], A(BR)[2:], W(31338)[2:], A(BR)[2:], A(TOK)[2:], A(TOK)[2:], A(ALICE)[2:], A(BOB)[2:], W(amount)[2:], W(nonce)[2:], "00" * 32]
    return {"topics": [TOPIC_SENT, op_id, W(31338), A(BOB)], "data": "0x" + "".join(words), "transactionHash": "0x" + "ee" * 32, "blockNumber": "0x10"}


def test_status_sent_only_then_delivered_and_attestation_pool(tmp_path):
    op = "0x" + "77" * 32
    a = FakeChain(31337, sent_logs=[_sent_log(op)])
    b = FakeChain(31338)
    pool = tmp_path / "state.json"
    pool.write_text(json.dumps({"attestations": {op: {"epoch": 1, "sigs": {"0x1": "s", "0x2": "s"}}}}))
    c = _client(a, b, attestation_pool=str(pool))
    st = c.status(op, 31337)
    assert st.sent and st.sent["message"]["recipient"] == BOB and not st.delivered and st.deliverable_now
    assert st.attestations["count"] == 2 and st.state == "attested"
    b.delivered = True
    st2 = c.status(op, 31337)
    assert st2.delivered and st2.state == "delivered" and not st2.deliverable_now
    # unknown opId
    assert c.status("0x" + "00" * 32, 31337).state == "unknown"


def test_wait_delivered_timeout_with_fake_clock():
    op = "0x" + "77" * 32
    c = _client(FakeChain(31337, sent_logs=[_sent_log(op)]), FakeChain(31338))
    t = [0.0]
    sleeps = []
    st = c.wait_delivered(op, 31337, timeout_s=3, poll_s=1, sleep=lambda s: (sleeps.append(s), t.__setitem__(0, t[0] + s)), clock=lambda: t[0])
    assert not st.delivered and len(sleeps) == 4


def test_chains_from_deployments(tmp_path):
    for cid in (31337, 31338):
        (tmp_path / f"{cid}.json").write_text(json.dumps({"bridge": BR, "token": TOK, "tokenSymbol": "xSCI", "tokenDecimals": 12, "canonical": CANON, "lockbox": LB}))
    ch = chains_from_deployments(str(tmp_path), {31337: "http://a", 31338: "http://b"})
    assert ch[31337]["bridge"] == BR and ch[31338]["tokens"]["xSCI"] == TOK and ch[31337]["decimals"] == 12
