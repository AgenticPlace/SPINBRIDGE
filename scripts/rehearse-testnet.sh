#!/usr/bin/env bash
# rehearse-testnet.sh — the SPINBRIDGE testnet launch, step for step, on local anvil forks of Sepolia, Base Sepolia
# and Arc testnet (Circle's chain, USDC gas — SPINBRIDGE moves no USDC, so a fork of Arc runs it as is):
# the real deploy script (DeploySpinBridge.s.sol through Nick's CREATE2 factory, which both testnets have), the real
# attester + relayer process, and the full e2e assertions (scripts/e2e.mjs: same addresses on both chains, round trip,
# replay / 1-sig / wrong-domain / over-limit refused, attester rotation re-attests the same opId). Nothing is broadcast
# to a public network; the forks only read testnet state. tools/testnet_plan.mjs prints the same steps for the owner.
# Usage: bash scripts/rehearse-testnet.sh      env: FORK_A / FORK_B (RPC URLs), PORT_A / PORT_B, ASSET (xsci|xwar)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
FORK_A=${FORK_A:-https://ethereum-sepolia-rpc.publicnode.com}; FORK_B=${FORK_B:-https://base-sepolia-rpc.publicnode.com}
FORK_C=${FORK_C:-https://rpc.testnet.arc.io}
PORT_A=${PORT_A:-8701}; PORT_B=${PORT_B:-8702}; PORT_C=${PORT_C:-8703}
A=http://127.0.0.1:$PORT_A; B=http://127.0.0.1:$PORT_B; C=http://127.0.0.1:$PORT_C
ASSET=${ASSET:-xsci}
WORK="$HERE/.rehearse"; rm -rf "$WORK"; mkdir -p "$WORK"

for p in $PORT_A $PORT_B $PORT_C; do if cast chain-id -r http://127.0.0.1:$p >/dev/null 2>&1; then echo "port $p busy"; exit 1; fi; done
echo "▶ anvil forks: Sepolia ($FORK_A) on :$PORT_A, Base Sepolia ($FORK_B) on :$PORT_B"
anvil --fork-url "$FORK_A" --port $PORT_A --silent > "$WORK/anvil-a.log" 2>&1 & PA=$!
anvil --fork-url "$FORK_B" --port $PORT_B --silent > "$WORK/anvil-b.log" 2>&1 & PB=$!
anvil --fork-url "$FORK_C" --port $PORT_C --silent > "$WORK/anvil-c.log" 2>&1 & PC=$!
trap 'kill $PA $PB $PC 2>/dev/null || true' EXIT
for r in $A $B $C; do for i in $(seq 1 60); do cast chain-id -r $r >/dev/null 2>&1 && break; sleep 0.5; done; done
CA=$(cast chain-id -r $A); CB=$(cast chain-id -r $B); CC=$(cast chain-id -r $C)
[ "$CA" = 11155111 ] && [ "$CB" = 84532 ] && [ "$CC" = 5042002 ] || { echo "forks are $CA / $CB / $CC, expected 11155111 / 84532 / 5042002"; exit 1; }
# no key in this repository: each fork's anvil signs for its own dev accounts (scripts/anvil-accounts.sh)
. "$HERE/anvil-accounts.sh"; anvil_accounts $A
A0=${ACC[0]}; ALICE=${ACC[1]}; RELAYER=${ACC[3]}; A5=${ACC[5]}; A6=${ACC[6]}; A7=${ACC[7]}; DEV=("${ACC[@]:0:8}")
# public dev keys can carry EIP-7702 delegations on public chains; clear them on the forks
for r in $A $B $C; do for a in "${DEV[@]}"; do cast rpc anvil_setCode "$a" 0x -r $r > /dev/null; done; done
for r in $A $B $C; do [ "$(cast code 0x4e59b44847b379578588920cA78FbF26c0B4956C -r $r | wc -c)" -gt 3 ] || { echo "no Nick CREATE2 factory on $r"; exit 1; }; done
FROM_A=$(cast block-number -r $A); FROM_B=$(cast block-number -r $B); FROM_C=$(cast block-number -r $C)

echo "▶ DeploySpinBridge on Sepolia (canonical: mock $ASSET + lockbox) and Base Sepolia (remote)"
cd "$ROOT/contracts"
[ -e lib/forge-std/package.json ] || bash scripts/link-libs.sh
rm -f deployments/$CA.json deployments/$CB.json deployments/$CC.json
export SALT_TAG=spinbridge.rehearsal.v1 ATTESTERS="$A5,$A6,$A7" THRESHOLD=2 MOCK_HOLDER=$ALICE
case "$ASSET" in
  xsci) export TOKEN_NAME="SPIN xSCI" TOKEN_SYMBOL=xSCI TOKEN_DECIMALS=18 MINT_LIMIT=1000000000000000000000 BURN_LIMIT=1000000000000000000000; CANON=deploy-mock ;;
  xwar) export TOKEN_NAME="SPIN xwAR" TOKEN_SYMBOL=xwAR TOKEN_DECIMALS=12 MINT_LIMIT=1000000000000000 BURN_LIMIT=1000000000000000; CANON=deploy-mock-war ;;
  *) echo "unknown ASSET=$ASSET"; exit 1 ;;
esac
PEER_CHAIN_IDS=$CB,$CC CANONICAL=$CANON forge script script/DeploySpinBridge.s.sol --rpc-url $A --unlocked --sender $A0 --slow --broadcast -q > "$WORK/deploy-a.log" 2>&1 || { tail -20 "$WORK/deploy-a.log"; exit 1; }
PEER_CHAIN_IDS=$CA CANONICAL=none forge script script/DeploySpinBridge.s.sol --rpc-url $B --unlocked --sender $A0 --slow --broadcast -q > "$WORK/deploy-b.log" 2>&1 || { tail -20 "$WORK/deploy-b.log"; exit 1; }
PEER_CHAIN_IDS=$CA CANONICAL=none forge script script/DeploySpinBridge.s.sol --rpc-url $C --unlocked --sender $A0 --slow --broadcast -q > "$WORK/deploy-c.log" 2>&1 || { tail -20 "$WORK/deploy-c.log"; exit 1; }
python3 - "$CA" "$CB" "$CC" <<'PY'
import json, sys
a, b, c = (json.load(open(f"deployments/{x}.json")) for x in sys.argv[1:])
for k in ("factory", "token", "bridge"):
    assert a[k] == b[k] == c[k], f"{k} differs: {a[k]} / {b[k]} / {c[k]}"
    print(f"  {k:8} {a[k]}  (same on Sepolia, Base Sepolia and Arc testnet)")
PY

echo "▶ e2e assertions on the forks (the real relayer, both roles)"
cd "$ROOT"
RPC_A=$A RPC_B=$B CHAIN_A=$CA CHAIN_B=$CB FROM_A=$FROM_A FROM_B=$FROM_B node scripts/e2e.mjs 2>&1 | tee "$WORK/e2e.log" | grep -E "^(PASS|FAIL)|passed|failed" | tail -40
grep -q "^FAIL" "$WORK/e2e.log" && { echo "rehearsal FAILED"; exit 1; }

echo "▶ Sepolia → Arc testnet: 25 canonical locked, 25 xSCI delivered on Arc by the real relayer"
CAROL=${ACC[4]}   # recipient on Arc (not Arc testnet's blocklisted anvil #1)
j() { python3 -c "import json;print(json.load(open('contracts/deployments/$1.json'))['$2'])"; }
BR=$(j $CA bridge); TOK=$(j $CA token); CANONICAL_TOKEN=$(j $CA canonical)
AMT=$(( 25 * 10 ** ( $(j $CA tokenDecimals) ) ))
[ "$(cast call $BR 'peers(uint256)(address)' $CC -r $A)" = "$BR" ] && [ "$(cast call $BR 'peers(uint256)(address)' $CA -r $C)" = "$BR" ] || { echo "Sepolia ↔ Arc peers not wired"; exit 1; }
cast send $CANONICAL_TOKEN 'approve(address,uint256)' $BR $AMT --unlocked --from $ALICE -r $A > /dev/null
cast send $BR 'sendCanonical(address,uint256,uint256,address)' $TOK $AMT $CC $CAROL --unlocked --from $ALICE -r $A > /dev/null
cat > "$WORK/relayer-arc.json" <<JSON
{ "threshold": 2, "pollIntervalMs": 500, "confirmations": 0, "stateFile": "$WORK/state-arc.json",
  "chains": [ { "chainId": $CA, "name": "sepolia", "rpc": "$A", "bridge": "$BR", "fromBlock": $FROM_A },
              { "chainId": $CC, "name": "arc-testnet", "rpc": "$C", "bridge": "$BR", "fromBlock": $FROM_C } ] }
JSON
for i in 1 2 3 4; do
  CONFIG="$WORK/relayer-arc.json" SPINBRIDGE_ATTESTER_ACCOUNTS="$A5,$A6,$A7" \
    SPINBRIDGE_RELAYER_ACCOUNT=$RELAYER node relayer/relayer.mjs --once --role both --live >> "$WORK/relayer-arc.log" 2>&1 || true
  [ "$(cast call $TOK 'balanceOf(address)(uint256)' $CAROL -r $C | awk '{print $1}')" = "$AMT" ] && break; sleep 0.7
done
[ "$(cast call $TOK 'balanceOf(address)(uint256)' $CAROL -r $C | awk '{print $1}')" = "$AMT" ] || { tail -15 "$WORK/relayer-arc.log"; echo "not delivered on Arc"; exit 1; }
echo "  ✔ carol holds 25 $(j $CA tokenSymbol) on Arc testnet (same token address as on Sepolia), no bridge fee"
rm -f contracts/deployments/$CA.json contracts/deployments/$CB.json contracts/deployments/$CC.json   # a rehearsal records nothing as deployed
echo "✔ SPINBRIDGE testnet rehearsal passed on forks of Sepolia, Base Sepolia and Arc testnet ($ASSET)"
