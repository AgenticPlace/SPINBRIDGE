#!/usr/bin/env node
// attester.mjs — convenience entry: `node attester.mjs` == `node relayer.mjs --role attester`.
// An attester never needs SPINBRIDGE_RELAYER_PK and never submits a transaction; it only signs.
process.argv.push('--role', 'attester');
await import('./relayer.mjs');
