# Create3d (included)

`Create3d.sol` is the deterministic deploy factory the Create3d token path deploys through. It is included
here as source to read, byte for byte the file in DeltaVerse `contracts-evm/create3d` (MIT, in-house).
**It is not compiled by this project and must not be deployed from here.**

The factory sits at `0xa5A2581d564248801cc5e06DbB764c99c170320A` on every chain because it was placed
through the CREATE2 proxy at `0x4e59b44847b379578588920cA78FbF26c0B4956C` with the salt
`keccak256("deltaverse.create3d.v1")` and the creation code in
[`../artifacts/create3d/Create3d.json`](../artifacts/create3d/Create3d.json). That address depends on every
byte of the creation code, including the metadata hash the compiler appends, so a fresh compile lands
somewhere else. Place the factory from the artifact only.

| | |
|---|---|
| canonical address | `0xa5A2581d564248801cc5e06DbB764c99c170320A` |
| runtime code hash | `0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7` |
| needs | the CREATE2 proxy `0x4e59…956C`, and an EVM with PUSH0 (Shanghai or later) |

`contracts/test-create3d/` holds the artifact to that address and hash, and
`SpinXERC20Create3dFactory` refuses any Create3d whose runtime code hash is not that one.

How SPINBRIDGE uses it: [`docs/TOKEN_DEPLOY.md`](../../docs/TOKEN_DEPLOY.md).
