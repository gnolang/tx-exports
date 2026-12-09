# affinity/graph

The affinity graph, implementing `p/moul/affinity`'s `Reader` on a `p/moul/lineage`
map: progressive discovery (two mutual hops), clusters (label propagation on touch)
and an incremental matching that improves on Gale-Shapley for a one-sided,
many-to-many, moving market.

```go
g, _ := graph.NewGraph("", nil, lineage.Root)            // a root graph
g.Set("", caller, to, 80, height)                        // always for the verified caller
g.Propose("", caller, to, height)                        // k=8 slots, displaces the weakest

mine, _ := graph.NewGraph("example:", v1.Reader(), lineage.Follow) // build on somebody's
```

A realm owns its `*Graph`, keeps it unexported and hands out `View` (read-only, a
value type). `Rich`/`Enrich` join a base graph with a successor's extension map (tags
per edge, a profile per person) using `lineage.Join`.

Bounds: `MaxOut = 64` edges per person per scope, `HopFanout = 16`, `MaxSuggest = 20`,
`MatchSlots = 8`, `MaxBumps = 4` per `BumpWindow = 1000` blocks. Why each, and what it
costs: [DESIGN.md](../DESIGN.md). Live demo: the realms under `r/moul/affinity`.
