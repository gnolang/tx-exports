# affinity, generation 1

The canonical affinity graph. People declare how they feel about each other (-100..100,
per scope); only mutual ties count for suggestions, clusters and matches. Demo of
`p/moul/affinity/graph` over `p/moul/lineage`, on a B+ tree: about 2.5 KB of storage
per edge (DESIGN.md, "Storage layout and bounds").

- Anyone: `Set`, `Remove`, `Propose`, `Unmatch`, `Refresh`.
- Private affinity, a commitment only its object can read and answer: `SetPublicKey`,
  `Commit`, `Reveal` (the answer, both edges appear), `Withdraw`, and `Sweep` for anybody's
  expired one (the sweeper collects its deposit). Threat model: DESIGN.md, "Private
  affinity".
- Owner (the deployer): `Pause(heir)` (one way; calling it again renames the heir
  until the first has acted), `Freeze`, `AllowExtension(path)`,
  `TransferOwnership`.
- Heir only, while paused: `Migrate(n)`, and `SetHeirReader(view)` (once) to register its own
  graph (an heir built over `Reader()`) for followers (`graph.Reparent`) and generation 2.
  Nothing else (no single-row `Free`: it would leave an edge's twin index row behind).
  The heir realm must be public: this realm stores a reference to its graph.
- Registered extension only: `ExtSet`, `ExtPropose`, `ExtUnmatch`, attributed to the
  signer (why that is safe here: DESIGN.md, "Extend").
- Reads for other realms: `Reader()`, a `graph.View`; `HeirReader()` once the heir
  registered. The address page is `p/moul/affinity/page`, reusable over any Reader.

No snapshots: a realm that wants the graph as it was runs its own snapshotting graph
(see `examples/snapshot`) or reads a frozen generation.

Render: the home page, and `:<address>[?scope=<scope>]` with the person's ties,
suggestions, matches and declarations, every address a link and every action a
prefilled call. Map of the whole chain: [`../README.md`](../README.md).
