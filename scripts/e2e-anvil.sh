#!/usr/bin/env bash
# e2e-anvil.sh — SPINBRIDGE full local proof: two anvil chains, deterministic deploy on both, the real
# relayer process, and scripts/e2e.mjs asserting the round trip + negatives + attester rotation.
# No public network is touched. Usage: bash scripts/e2e-anvil.sh   (from anywhere)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
CHAIN_A=${CHAIN_A:-31337}; CHAIN_B=${CHAIN_B:-31338}
ASSET=${ASSET:-xsci}   # xsci = 18-dec SCIEN·TIFIC-shaped canonical (default) | xwar = 12-dec wAR-shaped canonical
PORT_A=${PORT_A:-8545};    PORT_B=${PORT_B:-8546}
RPC_A="http://127.0.0.1:$PORT_A"; RPC_B="http://127.0.0.1:$PORT_B"
WORK="$HERE/.e2e"; mkdir -p "$WORK"
command -v anvil >/dev/null || { echo "anvil not found (foundry)"; exit 1; }
command -v forge >/dev/null || { echo "forge not found (foundry)"; exit 1; }
command -v node  >/dev/null || { echo "node not found"; exit 1; }

# anvil default accounts: 0 deployer/owner, 1 alice, 2 bob, 3 relayer, 5/6/7 attesters
K0=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
ALICE=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
A5=0x9965507D1a55bcC2695C58ba16FB37d819B0A4dc; A6=0x976EA74026E726554dB657fA54763abd0C3a0aa9; A7=0x14dC79964da2C08b23698B3D3cc7Ca32193d9955

pids=()
cleanup() { for p in "${pids[@]:-}"; do kill "$p" 2>/dev/null || true; done; }
trap cleanup EXIT

if curl -s -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' "$RPC_A" >/dev/null 2>&1; then
  echo "!! something already listens on $RPC_A — stop it first (pkill -x anvil)"; exit 1; fi
echo "▶ starting anvil A (chain $CHAIN_A :$PORT_A) and B (chain $CHAIN_B :$PORT_B)"
anvil --chain-id "$CHAIN_A" --port "$PORT_A" --silent > "$WORK/anvil-a.log" 2>&1 & pids+=($!)
anvil --chain-id "$CHAIN_B" --port "$PORT_B" --silent > "$WORK/anvil-b.log" 2>&1 & pids+=($!)
for rpc in "$RPC_A" "$RPC_B"; do
  for i in $(seq 1 50); do
    curl -s -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' "$rpc" >/dev/null 2>&1 && break
    sleep 0.2; done
done

cd "$ROOT/contracts"
[ -e lib/forge-std/package.json ] || bash scripts/link-libs.sh
rm -f "deployments/$CHAIN_A.json" "deployments/$CHAIN_B.json"
export SALT_TAG=${SALT_TAG:-spinbridge.e2e.v1} ATTESTERS="$A5,$A6,$A7" THRESHOLD=2 MOCK_HOLDER=$ALICE
case "$ASSET" in
  xsci) export TOKEN_NAME="SPIN xSCI" TOKEN_SYMBOL=xSCI TOKEN_DECIMALS=18 MINT_LIMIT=1000000000000000000000 BURN_LIMIT=1000000000000000000000; CANON=deploy-mock ;;
  xwar) export TOKEN_NAME="SPIN xwAR" TOKEN_SYMBOL=xwAR TOKEN_DECIMALS=12 MINT_LIMIT=1000000000000000 BURN_LIMIT=1000000000000000; CANON=deploy-mock-war ;;   # 1000 wAR/day at 12 dec
  *) echo "unknown ASSET=$ASSET (xsci|xwar)"; exit 1 ;;
esac
echo "▶ deploying on A (canonical chain: $ASSET mock canonical + lockbox, $TOKEN_DECIMALS dec)"
PEER_CHAIN_IDS=$CHAIN_B CANONICAL=$CANON forge script script/DeploySpinBridge.s.sol --rpc-url "$RPC_A" --private-key $K0 --broadcast -q 2>&1 | grep -E '\(deployed\)|\(live\)|canonical|wAR|wired|wrote|Error|revert' || true
echo "▶ deploying on B (remote chain)"
PEER_CHAIN_IDS=$CHAIN_A CANONICAL=none        forge script script/DeploySpinBridge.s.sol --rpc-url "$RPC_B" --private-key $K0 --broadcast -q 2>&1 | grep -E '\(deployed\)|\(live\)|wired|wrote|Error|revert' || true

mkdir -p "$WORK/deployments-$ASSET" && cp "deployments/$CHAIN_A.json" "deployments/$CHAIN_B.json" "$WORK/deployments-$ASSET/"

echo "▶ running e2e assertions ($ASSET)"
cd "$ROOT"
RPC_A=$RPC_A RPC_B=$RPC_B CHAIN_A=$CHAIN_A CHAIN_B=$CHAIN_B node scripts/e2e.mjs

echo "▶ SDK live tests (JS, then Python if pytest is available)"
RPC_A=$RPC_A RPC_B=$RPC_B CHAIN_A=$CHAIN_A CHAIN_B=$CHAIN_B node sdk/js/sdk.test.mjs
if python3 -c "import pytest, httpx" 2>/dev/null; then
  SPINBRIDGE_E2E=1 RPC_A=$RPC_A RPC_B=$RPC_B CHAIN_A=$CHAIN_A CHAIN_B=$CHAIN_B python3 -m pytest sdk/python -q
else
  echo "(python pytest/httpx not available — skipping Python SDK live test)"
fi
