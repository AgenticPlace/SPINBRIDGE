"""LIVE test against the two anvils from scripts/e2e-anvil.sh. Skipped unless SPINBRIDGE_E2E=1."""

from __future__ import annotations

import json
import os

import pytest

pytestmark = pytest.mark.skipif(os.environ.get("SPINBRIDGE_E2E") != "1", reason="needs the two-anvil e2e (SPINBRIDGE_E2E=1)")

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))


def test_quote_and_status_against_anvils():
    from spinbridge import SpinBridgeClient, chains_from_deployments

    a, b = int(os.environ.get("CHAIN_A", 31337)), int(os.environ.get("CHAIN_B", 31338))
    rpcs = {a: os.environ.get("RPC_A", "http://127.0.0.1:8545"), b: os.environ.get("RPC_B", "http://127.0.0.1:8546")}
    chains = chains_from_deployments(os.path.join(ROOT, "contracts", "deployments"), rpcs)
    sym = next(iter(chains[a]["tokens"]))
    dec = chains[a]["decimals"]
    c = SpinBridgeClient(chains, attestation_pool=os.path.join(ROOT, "scripts", ".e2e", "state.json"))
    q = c.quote(a, b, sym, 3 * 10**dec, canonical=True)
    assert q.deliverable, q.reasons
    assert q.net == 3 * 10**dec and q.decimals == dec and q.route.lockbox
    bad = c.quote(a, b, "0x000000000000000000000000000000000000dEaD", 10**dec)
    assert "unknown-route" in bad.reasons
    plan = c.build_send(a, b, sym, 10**dec, "0x70997970C51812dc3A010C7d01b50e0d17dc79C8", "0x70997970C51812dc3A010C7d01b50e0d17dc79C8", canonical=True)
    assert plan.send_tx["to"].lower() == chains[a]["bridge"].lower()
    # the first opId the e2e delivered
    with open(os.path.join(ROOT, "scripts", ".e2e", "results.json"), "r", encoding="utf-8") as fh:
        res = json.load(fh)
    st = c.status(res["opId1"], a)
    assert st.delivered and st.state == "delivered" and st.sent is not None
