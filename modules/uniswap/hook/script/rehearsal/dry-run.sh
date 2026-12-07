#!/usr/bin/env bash
# dry-run.sh: runs script/rehearsal/DryRun.s.sol against the live state of each testnet the deploy script knows.
# DryRun.s.sol runs the three operator scripts unchanged (deploy, pool, swap) in one in-memory simulation and
# checks the result against the official v4 PoolManager on that chain. No key is loaded, no anvil is started,
# forge is never given --broadcast, and forge's own record of the simulated transactions goes to a temp directory.
#
#   script/rehearsal/dry-run.sh                      all three chains
#   script/rehearsal/dry-run.sh base-sepolia         one chain (sepolia | base-sepolia | unichain-sepolia)
#   SENDER=0x... script/rehearsal/dry-run.sh         simulate as another address (default: agent-8004)
#   HEAVY_LOCK=/path/to/lock script/rehearsal/dry-run.sh   take a lock around each forge run on a small machine
set -uo pipefail
H=$(cd "$(dirname "$0")/../.." && pwd)
SENDER=${SENDER:-0x80040C8C06B886654bCc48fFf648514b7A2dC9F0}
W=$(mktemp -d "${TMPDIR:-/tmp}/ap-hook-dry-XXXX"); trap 'rm -rf "$W"' EXIT
rpc() {
  case $1 in
    sepolia)          echo "${SEPOLIA_RPC:-https://ethereum-sepolia-rpc.publicnode.com}";;
    base-sepolia)     echo "${BASE_SEPOLIA_RPC:-https://sepolia.base.org}";;
    unichain-sepolia) echo "${UNICHAIN_SEPOLIA_RPC:-https://sepolia.unichain.org}";;
    *) return 1;;
  esac
}
CHAINS=("$@"); [[ ${#CHAINS[@]} -eq 0 ]] && CHAINS=(sepolia base-sepolia unichain-sepolia)
cd "$H"
echo "# uniswap/hook dry run, $(date -u +%Y-%m-%dT%H:%M:%SZ), $(forge --version | head -1)"
echo "# sender $SENDER (simulated; no key loaded, nothing sent)"
pass=0; fail=0
for c in "${CHAINS[@]}"; do
  url=$(rpc "$c") || { echo "unknown chain: $c"; exit 1; }
  echo "## $c: forge script script/rehearsal/DryRun.s.sol --rpc-url $url --sender $SENDER"
  cmd=(forge script script/rehearsal/DryRun.s.sol --rpc-url "$url" --sender "$SENDER")
  [[ -n ${HEAVY_LOCK:-} ]] && cmd=(flock "$HEAVY_LOCK" "${cmd[@]}")
  if FOUNDRY_SPARSE_MODE=true FOUNDRY_BROADCAST="$W/broadcast" "${cmd[@]}" > "$W/$c.out" 2>&1 \
     && grep -q "DRY RUN PASSED" "$W/$c.out"; then
    pass=$((pass+1)); sed -n '/--- dry run summary ---/,/DRY RUN PASSED/p' "$W/$c.out"
    grep -E "Estimated (gas price|total gas used|amount required)" "$W/$c.out"
    echo "PASS  $c"
  else
    fail=$((fail+1)); tail -25 "$W/$c.out"; echo "FAIL  $c"
  fi
done
echo "$pass passed, $fail failed"
[[ $fail == 0 ]]
