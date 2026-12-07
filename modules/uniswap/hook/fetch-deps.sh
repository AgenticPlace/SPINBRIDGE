#!/usr/bin/env bash
# fetch-deps.sh: fetch the hook's pinned dependencies into lib/ (gitignored, ~420 MB).
# Only OpenZeppelin/uniswap-hooks is cloned; the hook needs its v4-core, openzeppelin-contracts and forge-std submodules.
# (v4-periphery's own nested submodules can fail to clone; the hook does not use v4-periphery.)
set -euo pipefail
cd "$(dirname "$0")"
[[ -d lib/uniswap-hooks/.git ]] || git clone -q https://github.com/OpenZeppelin/uniswap-hooks lib/uniswap-hooks
git -C lib/uniswap-hooks checkout -q b5f10574f943911635754dd76ed6ce95858b7d93
for m in lib/v4-core lib/openzeppelin-contracts lib/forge-std; do
  git -C lib/uniswap-hooks submodule update -q --init --recursive "$m"
done
git -C lib/uniswap-hooks submodule status | grep -E "v4-core|openzeppelin-contracts|forge-std"
