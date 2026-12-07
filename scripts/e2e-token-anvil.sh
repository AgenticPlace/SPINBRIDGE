#!/usr/bin/env bash
# e2e-token-anvil.sh — the Create3d token path on two local anvil chains. No public network is touched.
# Deploys a SpinBridge on each chain (the existing CREATE2 script), then one token family through Create3d with a
# DIFFERENT name and a DIFFERENT owner on each chain, and checks: one token address on both chains, the address
# the off-chain predictor gives, limits seeded for a token the broadcaster does not own, routes and lockbox wired
# on the bridge, the lockbox 1:1, a mined vanity salt, a second run changes nothing, and other decimals are another address.
# Usage: bash scripts/e2e-token-anvil.sh   (from anywhere)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
CHAIN_A=31337; CHAIN_B=31338
PORT_A=${PORT_A:-8555}; PORT_B=${PORT_B:-8556}
RPC_A="http://127.0.0.1:$PORT_A"; RPC_B="http://127.0.0.1:$PORT_B"
WORK="$HERE/.e2e"; mkdir -p "$WORK"
for t in anvil forge cast node; do command -v $t >/dev/null || { echo "$t not found"; exit 1; }; done

# anvil default accounts: 0 deployer, 1 alice (holds the mock canonical), 4 the token's owner on B, 5/6/7 attesters
K0=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
K1=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
A0=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
ALICE=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
A4=0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65
A5=0x9965507D1a55bcC2695C58ba16FB37d819B0A4dc; A6=0x976EA74026E726554dB657fA54763abd0C3a0aa9; A7=0x14dC79964da2C08b23698B3D3cc7Ca32193d9955
TAG=spinbridge.e2e.token.v1; SYMBOL=xE2E; LIMIT=1000000000000000000000

pids=(); cleanup() { for p in "${pids[@]:-}"; do kill "$p" 2>/dev/null || true; done; }; trap cleanup EXIT
up() { curl -s -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' "$1" >/dev/null 2>&1; }
if up "$RPC_A" || up "$RPC_B"; then echo "!! something already listens on $RPC_A or $RPC_B — stop it first"; exit 1; fi
echo "▶ starting anvil A (chain $CHAIN_A :$PORT_A) and B (chain $CHAIN_B :$PORT_B)"
anvil --chain-id $CHAIN_A --port "$PORT_A" --silent > "$WORK/token-anvil-a.log" 2>&1 & pids+=($!)
anvil --chain-id $CHAIN_B --port "$PORT_B" --silent > "$WORK/token-anvil-b.log" 2>&1 & pids+=($!)
for rpc in "$RPC_A" "$RPC_B"; do for i in $(seq 1 50); do up "$rpc" && break; sleep 0.2; done; done

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
is() { if [ "$(echo "$2" | tr 'A-Z' 'a-z')" = "$(echo "$3" | tr 'A-Z' 'a-z')" ]; then ok "$1"; else no "$1 (got $2, want $3)"; fi; }
isnt() { if [ "$(echo "$2" | tr 'A-Z' 'a-z')" != "$(echo "$3" | tr 'A-Z' 'a-z')" ]; then ok "$1"; else no "$1 (both $2)"; fi; }
j() { node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(process.argv[2].split(".").reduce((a,k)=>a?.[k],o)??"")' "$1" "$2"; }
call() { local rpc=$1; shift; cast call --rpc-url "$rpc" "$@"; }

cd "$ROOT/contracts"
[ -e lib/forge-std/package.json ] || bash scripts/link-libs.sh
rm -f deployments/$CHAIN_A.json deployments/$CHAIN_B.json deployments/$CHAIN_A.$SYMBOL.json deployments/$CHAIN_B.$SYMBOL.json

echo "▶ a SpinBridge on each chain (the CREATE2 script; its own token is not used here)"
for side in "A $RPC_A $CHAIN_B" "B $RPC_B $CHAIN_A"; do set -- $side
  SALT_TAG=$TAG ATTESTERS="$A5,$A6,$A7" THRESHOLD=2 PEER_CHAIN_IDS=$3 CANONICAL=none \
    forge script script/DeploySpinBridge.s.sol --rpc-url "$2" --private-key $K0 --broadcast -q > "$WORK/token-bridge-$1.log" 2>&1 || { tail -20 "$WORK/token-bridge-$1.log"; exit 1; }
done
BRIDGE=$(j deployments/$CHAIN_A.json bridge)
is "the bridge is at one address on both chains" "$BRIDGE" "$(j deployments/$CHAIN_B.json bridge)"

deploy_token() { # side rpc peer name owner canonical
  FOUNDRY_PROFILE=create3d SALT_TAG=$TAG TOKEN_NAME="$4" TOKEN_SYMBOL=$SYMBOL TOKEN_DECIMALS=18 OWNER=$5 CANONICAL=$6 MOCK_HOLDER=$ALICE \
    BRIDGE=$BRIDGE MINT_LIMIT=$LIMIT BURN_LIMIT=$LIMIT PEER_CHAIN_IDS=$3 \
    forge script script/DeployToken.s.sol --rpc-url "$2" --private-key $K0 --broadcast > "$WORK/token-deploy-$1.log" 2>&1 || { tail -30 "$WORK/token-deploy-$1.log"; exit 1; }
  grep -E '\((deployed|live|placed, local chain)\)|mock|wired|TODO|wrote' "$WORK/token-deploy-$1.log" | sed 's/^/     /'
}
echo "▶ the token on A: canonical chain, owned by the broadcaster"
deploy_token A "$RPC_A" $CHAIN_B "E2E token, as named on A" $A0 deploy-mock
echo "▶ the token on B: another name, another owner"
deploy_token B "$RPC_B" $CHAIN_A "E2E token, as named on B" $A4 none

DA=deployments/$CHAIN_A.$SYMBOL.json; DB=deployments/$CHAIN_B.$SYMBOL.json
TOKEN=$(j $DA token); FACTORY=$(j $DA factory); LOCKBOX=$(j $DA lockbox); CANON=$(j $DA canonical)
is "one token address on both chains" "$TOKEN" "$(j $DB token)"
is "one factory address on both chains" "$FACTORY" "$(j $DB factory)"
is "the factory is the same code on both chains" "$(cast codehash --rpc-url $RPC_A $FACTORY)" "$(cast codehash --rpc-url $RPC_B $FACTORY)"
is "Create3d on A is the canonical runtime" "$(cast codehash --rpc-url $RPC_A 0xa5A2581d564248801cc5e06DbB764c99c170320A)" 0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7
isnt "the name differs between the chains" "$(call $RPC_A $TOKEN 'name()(string)')" "$(call $RPC_B $TOKEN 'name()(string)')"
is "owner on A is the broadcaster" "$(call $RPC_A $TOKEN 'owner()(address)')" $A0
is "owner on B is the other account" "$(call $RPC_B $TOKEN 'owner()(address)')" $A4
is "symbol on B" "$(call $RPC_B $TOKEN 'symbol()(string)')" "\"$SYMBOL\""
is "decimals on B" "$(call $RPC_B $TOKEN 'decimals()(uint8)')" 18
is "limits seeded on B, where the broadcaster does not own the token" "$(call $RPC_B $TOKEN 'mintingMaxLimitOf(address)(uint256)' $BRIDGE | cut -d' ' -f1)" $LIMIT
is "limits seeded on A" "$(call $RPC_A $TOKEN 'burningMaxLimitOf(address)(uint256)' $BRIDGE | cut -d' ' -f1)" $LIMIT
is "route A to B is the same address" "$(call $RPC_A $BRIDGE 'routes(address,uint256)(address)' $TOKEN $CHAIN_B)" $TOKEN
is "route B to A is the same address" "$(call $RPC_B $BRIDGE 'routes(address,uint256)(address)' $TOKEN $CHAIN_A)" $TOKEN
is "the token on A uses the lockbox" "$(call $RPC_A $TOKEN 'lockbox()(address)')" $LOCKBOX
is "the bridge on A knows the lockbox" "$(call $RPC_A $BRIDGE 'lockboxOf(address)(address)' $TOKEN)" $LOCKBOX
is "no lockbox on B" "$(call $RPC_B $TOKEN 'lockbox()(address)')" 0x0000000000000000000000000000000000000000
isnt "other decimals are another address" "$(call $RPC_A $FACTORY 'computeXERC20Address(address,string,uint8,bytes32)(address)' $A0 $SYMBOL 12 $(cast keccak "$TAG.token"))" $TOKEN

echo "▶ the off-chain predictor (no build, no chain) against what was deployed"
cd "$ROOT"
PRED=$(SALT_TAG=$TAG DEPLOYER=$A0 TOKEN_SYMBOL=$SYMBOL TOKEN_DECIMALS=18 CANONICAL=deploy-mock BRIDGE=$BRIDGE node deploy/token-deploy.mjs --local $CHAIN_A=$RPC_A,$CHAIN_B=$RPC_B --canonical-chain $CHAIN_A --json) || { no "the status tool reports a mismatch"; echo "$PRED" | tail -30; }
echo "$PRED" > "$WORK/token-status.json"
is "predicted factory" "$(j $WORK/token-status.json predicted.factory)" $FACTORY
is "predicted token" "$(j $WORK/token-status.json predicted.token)" $TOKEN
is "predicted mock canonical" "$(j $WORK/token-status.json canonical)" $CANON
is "predicted lockbox" "$(j $WORK/token-status.json predicted.lockbox)" $LOCKBOX
is "status on A" "$(j $WORK/token-status.json legs.0.status)" live
is "status on B" "$(j $WORK/token-status.json legs.1.status)" live
is "the factory on chain is the build in out-create3d" "$(j $WORK/token-status.json legs.0.factoryCodeHash)" "$(j $WORK/token-status.json expectedFactoryHash)"

echo "▶ the lockbox, 1:1 (alice locks 5 of the mock canonical)"
cast send --rpc-url $RPC_A --private-key $K1 $CANON 'approve(address,uint256)' $LOCKBOX 5000000000000000000 > /dev/null
cast send --rpc-url $RPC_A --private-key $K1 $LOCKBOX 'deposit(uint256)' 5000000000000000000 > /dev/null
is "alice holds 5 of the token" "$(call $RPC_A $TOKEN 'balanceOf(address)(uint256)' $ALICE | cut -d' ' -f1)" 5000000000000000000
is "supply equals what the lockbox holds" "$(call $RPC_A $TOKEN 'totalSupply()(uint256)' | cut -d' ' -f1)" "$(call $RPC_A $CANON 'balanceOf(address)(uint256)' $LOCKBOX | cut -d' ' -f1)"

echo "▶ a mined salt: the token lands at the vanity address, and the predictor agrees"
cd "$ROOT"
VAN=$(SALT_TAG=$TAG DEPLOYER=$A0 TOKEN_SYMBOL=xVAN TOKEN_DECIMALS=18 node deploy/token-vanity.mjs --prefix c0d --max 100000)
VSALT=$(echo "$VAN" | awk '/TOKEN_SALT/{print $2}'); VTOKEN=$(echo "$VAN" | awk '/^  token/{print $2}')
is "the search found the prefix c0d" "$(echo "$VTOKEN" | cut -c1-5)" 0xc0d
cd "$ROOT/contracts"; rm -f deployments/$CHAIN_B.xVAN.json
FOUNDRY_PROFILE=create3d SALT_TAG=$TAG TOKEN_SALT=$VSALT TOKEN_NAME="vanity" TOKEN_SYMBOL=xVAN TOKEN_DECIMALS=18 \
  forge script script/DeployToken.s.sol --rpc-url "$RPC_B" --private-key $K0 --broadcast > "$WORK/token-deploy-vanity.log" 2>&1 || { tail -30 "$WORK/token-deploy-vanity.log"; exit 1; }
is "deployed at the mined address" "$(j deployments/$CHAIN_B.xVAN.json token)" "$VTOKEN"
is "it is the token" "$(call $RPC_B $VTOKEN 'symbol()(string)')" '"xVAN"'

echo "▶ a second run on A changes nothing"
cd "$ROOT/contracts"
N0=$(cast nonce --rpc-url $RPC_A $A0)
deploy_token A2 "$RPC_A" $CHAIN_B "a name that must be ignored" $A0 deploy-mock
is "no transaction was sent" "$(cast nonce --rpc-url $RPC_A $A0)" "$N0"
is "the token kept its name" "$(call $RPC_A $TOKEN 'name()(string)')" '"E2E token, as named on A"'

echo
echo "SPINBRIDGE token e2e: $PASS/$((PASS + FAIL)) passed"
[ "$FAIL" = 0 ]
