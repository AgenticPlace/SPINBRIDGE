#!/usr/bin/env bash
# release-gate.sh — everything that must be green before any SPINBRIDGE testnet (and later mainnet) step is proposed
# to the owner. Runs each check, keeps going on failure, writes docs/GATE-REPORT.md (sha, tool versions, pass/fail,
# timings); exit 1 if any failed. Nothing here signs or broadcasts to a public network: the e2e runs on local anvils
# and the rehearsal on local forks.
#   bash scripts/release-gate.sh             # everything (the rehearsal and the testnet probe read public RPCs)
#   bash scripts/release-gate.sh --offline   # without them
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OFFLINE=0; [ "${1:-}" = "--offline" ] && OFFLINE=1
LOGS="$ROOT/.gate"; rm -rf "$LOGS"; mkdir -p "$LOGS"
REPORT="$ROOT/docs/GATE-REPORT.md"
ROWS=(); FAILED=0
step() { # name, needs-network(0|1), command…  (output is captured to a file first: grep -q on a live pipe + pipefail lies)
  local name=$1 net=$2; shift 2
  local log="$LOGS/$(echo "$name" | tr ' /()+,' '______').log" t0=$SECONDS
  if [ "$net" = 1 ] && [ "$OFFLINE" = 1 ]; then ROWS+=("| $name | skipped (offline) | | |"); echo "– $name (skipped, offline)"; return; fi
  printf '▶ %s … ' "$name"
  if (cd "$ROOT" && eval "$@") > "$log" 2>&1; then
    ROWS+=("| $name | **pass** | $((SECONDS - t0)) s | $(grep -v '^\s*$' "$log" | tail -1 | tr '|' '/' | cut -c1-110) |"); echo "pass ($((SECONDS - t0)) s)"
  else
    FAILED=$((FAILED + 1)); ROWS+=("| $name | **FAIL** | $((SECONDS - t0)) s | see .gate/$(basename "$log") |"); echo "FAIL (see $log)"; tail -15 "$log"
  fi
}
step "forge build + test (unit + 512-run fuzz)" 0 'cd contracts && forge build > /dev/null && forge test > "$LOGS/forge.txt" 2>&1; grep -E "tests passed" "$LOGS/forge.txt" | tail -1; grep -Eq "tests passed, 0 failed" "$LOGS/forge.txt"'
step "forge test, Create3d token path (shanghai profile)" 0 'cd contracts && FOUNDRY_PROFILE=create3d forge test > "$LOGS/forge-create3d.txt" 2>&1; grep -E "tests passed" "$LOGS/forge-create3d.txt" | tail -1; grep -Eq "tests passed, 0 failed" "$LOGS/forge-create3d.txt"'
step "token selftest (Create3d address vectors)" 0 'node deploy/token-selftest.mjs > "$LOGS/token-selftest.txt" 2>&1; tail -1 "$LOGS/token-selftest.txt"; grep -q " 0 failed" "$LOGS/token-selftest.txt"'
step "modules/uniswap/hook: forge test (needs ./fetch-deps.sh)" 0 'cd modules/uniswap/hook && [ -e lib/uniswap-hooks/src/base/BaseHook.sol ] || { echo "lib/ missing: run modules/uniswap/hook/fetch-deps.sh"; exit 1; }; : > "$LOGS/unihook.txt"; for f in AgentHolderFeeHook HolderSwapRouter AgentHolderFeeHookLookups BridgedTokenPool HolderFeeHook; do FOUNDRY_SPARSE_MODE=true forge test --match-path "test/$f.t.sol" >> "$LOGS/unihook.txt" 2>&1 || exit 1; done; N=$(grep -oE "[0-9]+ tests passed" "$LOGS/unihook.txt" | awk "{s+=\$1} END {print s}"); echo "$N tests passed"; [ "$N" -ge 80 ] && bash export/export-abi.sh --check && node export/selftest.mjs | tail -1 | grep " 0 failed" && ! grep -q "FAIL" "$LOGS/unihook.txt"'
step "modules/pontifex: forge test" 0 'cd modules/pontifex && { [ -e lib/forge-std/src/Test.sol ] || bash scripts/link-libs.sh > /dev/null 2>&1; } && forge test > "$LOGS/pontifex.txt" 2>&1; grep -E "tests passed" "$LOGS/pontifex.txt" | tail -1; grep -Eq "tests passed, 0 failed" "$LOGS/pontifex.txt"'
step "slither: High/Medium triaged" 0 'python3 scripts/slither_gate.py'
step "no private key written in the repository" 0 'node scripts/no-keys.mjs > "$LOGS/no-keys.txt" 2>&1; tail -1 "$LOGS/no-keys.txt"; grep -q ": 0 key(s) found" "$LOGS/no-keys.txt"'
step "relayer selftest" 0 'node relayer/selftest.mjs > "$LOGS/selftest.txt" 2>&1; tail -1 "$LOGS/selftest.txt"; grep -q " 0 failed" "$LOGS/selftest.txt"'
step "relayer: deliveries that land (anvil, mining off)" 0 'node relayer/send.anvil.mjs > "$LOGS/send.txt" 2>&1; tail -1 "$LOGS/send.txt"; grep -q " 0 failed" "$LOGS/send.txt"'
step "SDK JS selftest" 0 'node sdk/js/selftest.mjs > "$LOGS/sdkjs.txt" 2>&1; tail -1 "$LOGS/sdkjs.txt"; grep -q " 0 failed" "$LOGS/sdkjs.txt"'
step "SDK Python unit" 0 '"${PYTHON:-python3}" -m pytest -q sdk/python > "$LOGS/sdkpy.txt" 2>&1; RC=$?; tail -1 "$LOGS/sdkpy.txt"; [ $RC = 0 ] && grep -Eq "[0-9]+ passed" "$LOGS/sdkpy.txt"'   # the exit code decides: a collection error (a missing httpx) is a FAIL, not a pass with no tests run
step "deploy predictions (mainnet legs, offline)" 0 'node deploy/deploy-multichain.mjs --offline > "$LOGS/predict.txt" 2>&1 && git diff --quiet deploy/spinbridge-legs.json && echo "predictions unchanged"'
step "e2e two anvils (xSCI) + SDK live" 0 'bash scripts/e2e-anvil.sh > "$LOGS/e2e-xsci.txt" 2>&1; grep -E "e2e: [0-9]+/[0-9]+ passed" "$LOGS/e2e-xsci.txt"; ! grep -q "^FAIL" "$LOGS/e2e-xsci.txt" && grep -q "e2e: .* passed" "$LOGS/e2e-xsci.txt"'
step "e2e two anvils (12-decimal xwAR)" 0 'ASSET=xwar bash scripts/e2e-anvil.sh > "$LOGS/e2e-xwar.txt" 2>&1; grep -E "e2e: [0-9]+/[0-9]+ passed" "$LOGS/e2e-xwar.txt"; ! grep -q "^FAIL" "$LOGS/e2e-xwar.txt" && grep -q "e2e: .* passed" "$LOGS/e2e-xwar.txt"'
step "e2e two anvils, tokens through Create3d" 0 'bash scripts/e2e-token-anvil.sh > "$LOGS/e2e-token.txt" 2>&1; grep -E "token e2e: [0-9]+/[0-9]+ passed" "$LOGS/e2e-token.txt"; ! grep -q "^FAIL" "$LOGS/e2e-token.txt" && grep -q "token e2e: .* passed" "$LOGS/e2e-token.txt"'
step "testnets reachable, Nick present (probe)" 1 'node deploy/deploy-multichain.mjs --legs deploy/spinbridge-testnet-legs.json > "$LOGS/probe.txt" 2>&1; grep -cE "not-deployed|live" "$LOGS/probe.txt" | grep -q "^5$" && echo "5/5 testnets reachable"'
step "testnet rehearsal (forks: Sepolia, Base Sepolia, Arc testnet)" 1 'bash scripts/rehearse-testnet.sh > "$LOGS/rehearse.txt" 2>&1; tail -1 "$LOGS/rehearse.txt"; grep -q "rehearsal passed" "$LOGS/rehearse.txt"'
{
  echo "# SPINBRIDGE release gate report"
  echo
  echo "Generated by \`scripts/release-gate.sh$([ $OFFLINE = 1 ] && echo ' --offline')\` on $(date -u '+%Y-%m-%d %H:%M UTC')."
  echo "$(git -C "$ROOT" rev-parse --short HEAD)$(git -C "$ROOT" diff --quiet -- contracts relayer sdk scripts deploy || echo ' + uncommitted changes') · $(forge --version 2>/dev/null | head -1) · slither $(slither --version 2>/dev/null) · node $(node --version)"
  echo
  echo "| check | result | time | last line |"
  echo "|---|---|---|---|"
  printf '%s\n' "${ROWS[@]}"
  echo
  if [ "$FAILED" = 0 ]; then echo "**Gate: GREEN.** Next steps are the owner's: docs/DEPLOY.md §Testnets and \`node deploy/deploy-multichain.mjs --legs deploy/spinbridge-testnet-legs.json --plan\`."
  else echo "**Gate: RED — $FAILED check(s) failed.** Nothing may be proposed for a testnet or mainnet until it is green."; fi
} > "$REPORT"
echo; echo "report: $REPORT"
[ "$FAILED" = 0 ]
