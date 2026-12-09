# affinity, generation 1

The canonical affinity graph. People declare how they feel about each other (-100..100,
per scope); only mutual ties count for suggestions, clusters and matches. Demo of
`p/moul/affinity/graph` over `p/moul/lineage`.

- Anyone: `Set`, `Remove`, `Propose`, `Unmatch`, `Refresh`, `Snapshot`.
- Owner (the deployer): `Pause(heir)`, `Resume`, `Freeze`, `AllowExtension(path)`,
  `DropSnapshot`, `TransferOwnership`.
- Heir only, while paused: `Free(key)`, `Migrate(n)`. Nothing else.
- Registered extension only: `ExtSet`, `ExtPropose`, `ExtUnmatch`, attributed to the
  signer (why that is safe here: DESIGN.md, "Extend").
- Reads for other realms: `Reader()`, `SnapshotReader(id)`.

Render: the home page, and `:<address>[?scope=<scope>]`. Map of the whole chain:
[`../README.md`](../README.md).
