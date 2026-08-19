"""spinbridge/legs.py — build the `chains` map from forge deployments records or deploy/spinbridge-legs.json."""

from __future__ import annotations

import json
import os
from typing import Any


def chains_from_deployments(directory: str, rpcs: dict[int, str]) -> dict[int, dict[str, Any]]:
    """`directory` holds <chainId>.json written by contracts/script/DeploySpinBridge.s.sol."""
    chains: dict[int, dict[str, Any]] = {}
    for cid, rpc in rpcs.items():
        p = os.path.join(directory, f"{int(cid)}.json")
        with open(p, "r", encoding="utf-8") as fh:
            d = json.load(fh)
        chains[int(cid)] = {
            "rpc": rpc,
            "bridge": d["bridge"],
            "tokens": {d.get("tokenSymbol", "xSCI"): d["token"]},
            "canonical": d.get("canonical"),
            "lockbox": d.get("lockbox"),
            "decimals": int(d.get("tokenDecimals", 18)),
        }
    return chains


def chains_from_legs(legs_path: str, rpc_map: dict[int, str], *, asset: str = "xsci") -> dict[int, dict[str, Any]]:
    """From deploy/spinbridge-legs.json (predictedAddresses[asset]) + an rpc map. Only meaningful once live."""
    with open(legs_path, "r", encoding="utf-8") as fh:
        legs = json.load(fh)
    pa = (legs.get("predictedAddresses") or {}).get(asset) or {}
    fam = (legs.get("assets") or {}).get(asset) or {}
    if not pa.get("bridge") or not pa.get("token"):
        raise ValueError(f"legs.json has no predicted bridge/token for asset {asset}; run deploy/deploy-multichain.mjs --asset {asset}")
    chains: dict[int, dict[str, Any]] = {}
    for cid in fam.get("legs", []):
        cid = int(cid)
        if cid in rpc_map:
            chains[cid] = {"rpc": rpc_map[cid], "bridge": pa["bridge"], "tokens": {fam.get("tokenSymbol", asset): pa["token"]}, "decimals": int(fam.get("decimals", 18))}
    return chains
