# affinity example: snapshot

A contest in rounds. Entrants declare affinities in the contest's own graph; anyone
closes a round once 100 blocks have passed, and the round's standings are a snapshot
nothing declared afterwards can move. It keeps the last 4 rounds and drops older pins.

It is the one realm here built with `graph.Options{Snapshots: true}`: a snapshot needs
the copy-on-write tree, about 4.4x the storage per row of the B+ tree generation 1
uses, so only the realm that snapshots pays for it.

```go
var g, _ = graph.NewRoot("", graph.Options{Snapshots: true})
id, _ := g.Snapshot()       // O(1): shares every node until the next write
round, _ := g.SnapshotView(id)
g.DropSnapshot(oldID)       // releases what only that pin kept alive
```
