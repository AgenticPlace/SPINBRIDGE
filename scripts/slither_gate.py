"""scripts/slither_gate.py — the release gate's Slither step: fails on any High/Medium finding not triaged.

Runs Slither on contracts/ (lib, test, script filtered) — or reads a report already written — and matches each
High/Medium finding against contracts/slither-triage.json by (check, Contract.function). Prints the table; exit 1 on
anything unexplained.   python3 scripts/slither_gate.py [--json report.json]
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONTRACTS = os.path.join(ROOT, "contracts")


def main() -> int:
    if "--json" in sys.argv:
        report = json.load(open(sys.argv[sys.argv.index("--json") + 1]))
    else:
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "s.json")
            subprocess.run(["slither", ".", "--filter-paths", "lib/|test/|script/|node_modules/", "--json", out], cwd=CONTRACTS, capture_output=True)
            if not os.path.exists(out):
                sys.exit("slither produced no report (pip install slither-analyzer)")
            report = json.load(open(out))
    accepted = {(a["check"], a["target"]) for a in json.load(open(os.path.join(CONTRACTS, "slither-triage.json")))["accepted"]}
    bad = 0
    for r in report["results"].get("detectors", []):
        if r["impact"] not in ("High", "Medium"):
            continue
        el = next((e for e in r["elements"] if e["type"] == "function"), None) or r["elements"][0]
        parent = el.get("type_specific_fields", {}).get("parent", {}).get("name", "")
        target = f"{parent}.{el['name']}" if parent else el["name"]
        ok = (r["check"], target) in accepted or (r["check"], "*") in accepted
        bad += not ok
        print(f"{'ok  ' if ok else 'NEW '} {r['impact']:<6} {r['check']:<20} {target}")
    print(f"slither: {bad} untriaged High/Medium finding(s)" if bad else "slither: every High/Medium finding is triaged (contracts/slither-triage.json)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
