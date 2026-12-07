#!/usr/bin/env bash
# anvil-accounts.sh — source it. No private key is written anywhere in this repository.
# A local anvil holds its own dev keys and signs for its accounts when asked, so every local run here names an
# ACCOUNT and lets the node sign:
#   forge script … --unlocked --sender <account> --slow   cast send … --unlocked --from <account>
#   (--slow: one transaction confirmed before the next. Without it forge sends a burst, the node can receive it out
#   of nonce order, and anvil then leaves the later ones queued forever: the deploy hangs.)
#   ethers: await provider.getSigner(<account>)           (eth_sendTransaction, eth_signTypedData_v4)
#   relayer: SPINBRIDGE_ATTESTER_ACCOUNTS / SPINBRIDGE_RELAYER_ACCOUNT
# The signatures are the same ones the keys would give; the keys never leave the node, and never enter a file.
# scripts/no-keys.mjs (release gate, CI) fails the build if a dev key literal comes back.
anvil_accounts() { # rpc → ACC[0..], checksummed, in the node's own order
  mapfile -t ACC < <(cast rpc eth_accounts --rpc-url "$1" | tr -d '[]" ' | tr ',' '\n' | while read -r a; do [ -n "$a" ] && cast to-check-sum-address "$a"; done)
  [ "${#ACC[@]}" -ge 8 ] || { echo "the node at $1 holds ${#ACC[@]} unlocked accounts; these scripts need 8 (anvil starts with 10)"; return 1; }
}
