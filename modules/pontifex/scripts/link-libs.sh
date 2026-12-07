#!/usr/bin/env bash
# link-libs.sh — fetch the three libraries pontifex builds against, at pinned tags, into lib/ (gitignored).
# OpenZeppelin 5.6.1 ships its own foundry.toml naming an EVM version older forge builds cannot parse, and forge
# reads a library's config: those files are removed here, the Solidity is untouched.
set -euo pipefail
cd "$(dirname "$0")/.." && mkdir -p lib && cd lib
get() { [ -d "$(basename "$1")" ] || git clone -q --depth 1 --branch "$2" "https://github.com/$1"; }
get OpenZeppelin/openzeppelin-contracts v5.6.1
get OpenZeppelin/openzeppelin-contracts-upgradeable v5.6.1
get foundry-rs/forge-std v1.9.4
rm -f openzeppelin-contracts/foundry.toml openzeppelin-contracts-upgradeable/foundry.toml
rm -rf openzeppelin-contracts-upgradeable/lib
echo "pontifex libs ready"
