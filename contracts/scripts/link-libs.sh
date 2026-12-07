#!/usr/bin/env bash
# link-libs.sh — make contracts/lib reproducible without committing vendored code.
# Prefers the pinned local checkouts already on this machine (OpenZeppelin 5.0.2 — the last
# mcopy-free 5.x, required for the london build — and forge-std 1.15.0); falls back to
# `forge install` at the same pins.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$HERE/lib"; mkdir -p "$LIB"
OZ_LOCAL="${OZ_LOCAL:-/home/hacker/DeltaVerse/luv-multichain/bridge/lib/openzeppelin-contracts}"
FS_LOCAL="${FS_LOCAL:-/home/hacker/SPINTRADE/core/contracts/lib/forge-std}"   # moved from ~/PYTHAI/spintrade on 2026-08-29
link() { # name local-path git-url tag
  local name=$1 local=$2 url=$3 tag=$4
  if [ -e "$LIB/$name/package.json" ] || [ -e "$LIB/$name/foundry.toml" ]; then echo "lib/$name: present"; return; fi
  if [ -d "$local" ]; then ln -sfn "$local" "$LIB/$name"; echo "lib/$name -> $local"; return; fi
  echo "lib/$name: cloning $url@$tag"; git clone -q --depth 1 --branch "$tag" "$url" "$LIB/$name"
}
link openzeppelin-contracts "$OZ_LOCAL" https://github.com/OpenZeppelin/openzeppelin-contracts v5.0.2
link forge-std "$FS_LOCAL" https://github.com/foundry-rs/forge-std v1.15.0
OZV=$(grep -m1 '"version"' "$LIB/openzeppelin-contracts/package.json" | sed 's/[^0-9.]//g')
echo "openzeppelin-contracts $OZV; forge-std $(grep -m1 '"version"' "$LIB/forge-std/package.json" | sed 's/[^0-9.]//g')"
case "$OZV" in 5.0.*) ;; *) echo "WARN: OZ $OZV may use mcopy (>=5.1) and fail the london build; pin 5.0.2" ;; esac
