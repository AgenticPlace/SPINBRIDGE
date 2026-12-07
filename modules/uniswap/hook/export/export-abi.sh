#!/usr/bin/env bash
# export-abi.sh: write the ABIs another project needs into export/abi/. `--check` fails if they are stale.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=export/abi; TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
for c in HolderFeeHook IHolderFeeHook HolderSwapRouter AgentHolderFeeHook; do
  FOUNDRY_SPARSE_MODE=true forge inspect "$c" abi --json > "$TMP/$c.json"
done
if [ "${1:-}" = "--check" ]; then
  for f in "$TMP"/*.json; do cmp -s "$f" "$OUT/$(basename "$f")" || { echo "stale: $OUT/$(basename "$f") (run export/export-abi.sh)"; exit 1; }; done
  echo "abi export is current"
else
  mkdir -p "$OUT"; cp "$TMP"/*.json "$OUT/"; ls "$OUT"
fi
