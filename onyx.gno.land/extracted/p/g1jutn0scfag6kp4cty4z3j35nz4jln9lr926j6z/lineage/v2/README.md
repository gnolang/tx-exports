# lineage

An ordered string map with a parent, a lifecycle and a way to be succeeded. It sits on
a B+ tree (`p/nt/bptree`, ~490 B of storage per row), or on the copy-on-write tree of
`p/moul/cow` (~2,160 B per row) when built with `Options{Snapshots: true}`, the only
backend that can take an O(1) snapshot.

```go
m := lineage.New()                                                   // B+ tree, no snapshots
s, _ := lineage.NewWith(nil, lineage.Root, lineage.Options{Snapshots: true}) // cow
id, _ := s.Snapshot()                                                // refused on m
```

It answers the question every long-lived realm meets: the path is permanent, the code
is permanent, the data keeps growing, so how does a second generation take over or
build on top, without one transaction that moves everything and without either side
being able to wreck the other?

## Layers

```go
root := lineage.New()
child, _ := lineage.NewChild(root.View(), lineage.Follow) // reads through, writes locally
child.Delete("k")                                          // a tombstone if the parent has k
```

Reads look locally, then up the chain (at most `MaxDepth = 8` layers). Iteration
merges every layer in key order, local winning, tombstones hiding. A tombstone keeps
hiding a key the parent removes and adds back later, as a local value keeps winning.
`Reparent(r)` moves a FOLLOW map onto a successor of its parent (the caller checks it
is one; the graph package does). The parent is any
`Reader`: a live `View` (FOLLOW: later parent writes stay visible unless overridden)
or a `SnapshotReader(id)` (pinned at that moment, O(1) via a cow clone; ids are never
reused, and a frozen map refuses a snapshot because it is already its own).

## Lifecycle

```
        Pause(heir)               Freeze()
Live ---------------> Paused     Live -----------> Frozen (forever)
  ^                     |
  +------ Resume() -----+  only until the heir has acted
```

- **Paused(heir)**: writes refused. The heir, a realm path the owning realm verifies,
  may `Free(key)` (delete a row; the deposit goes to whoever signs) and `Migrate(n)`
  (hand over up to 64 rows and delete them here, in one call). It can never set a value.
- **Frozen**: nobody writes, ever. Any number of children may build on it, with no power.

## Join

`Join(base, ext)` reads two maps keyed identically as one, `Pair{Base, Ext}` per key:
the EXTEND path, where a successor owns only the fields the base lacks and writes base
fields through the base's own API.

## What was measured, not assumed

`testdata/heir_refund.txtar` runs on a real node: the storage refund of an heir's
`Free`/`Migrate` goes to the **transaction signer** (net of what the heir is charged),
and another realm **can** keep a `Pin` across transactions, but the pinned nodes stay
in the parent's storage, billed to the parent's next writers. Numbers and the
consequences in [`p/moul/affinity/DESIGN.md`](../affinity/DESIGN.md).

Values are strings on purpose: they cross realms, and an immutable string is not a
mutation handle. No API returns a `*Map`.
