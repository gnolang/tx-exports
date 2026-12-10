# affinity example: scoped

An ecosystem running its own affinity graph, writing only `example:` scopes, attached
to generation 1 in FOLLOW mode. It reads every global edge live and owns `example:`
outright: generation 1 accepts any scope, so its `example:` rows (anybody's) are hidden
here rather than mixed under this graph's matches and clusters. None of its writes
reach generation 1, and it has no power over it.

```go
var g, _ = graph.NewChild("example:", gen1.Reader(), graph.Options{})
g.Set("example:", caller, to, 50, runtime.ChainHeight()) // ours
g.Mutual("", a, b)                                        // generation 1's, live
```

If generation 1 is paused and migrated to an heir, the global rows leave with the
migration. Once the heir registers its reader in generation 1 (`gen1.SetHeirReader`),
anybody may call `Reparent`: this graph then reads through the heir, its own `example:`
rows untouched, without a redeploy. Only the heir generation 1 registered is accepted,
and `graph.Reparent` checks again that it was built directly over generation 1.
