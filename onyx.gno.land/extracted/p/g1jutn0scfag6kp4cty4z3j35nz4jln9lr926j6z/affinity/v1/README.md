# affinity

The interface and value types of an affinity graph, and nothing else: no state, no
storage, no import outside the standard library. Depend on this package when you only
want to READ a graph: accept an `affinity.Reader` and you take the canonical realm's
first generation, its richer second generation, a scoped copy, or
an implementation that has nothing to do with this repository.

```go
func Teams(r affinity.Reader, scope string, people []address) { ... }

r.Suggest("", addr, 5)   // people addr may like: two mutual hops out
r.Mutual("", a, b)       // min(w(a,b), w(b,a)) when both are positive, else 0
r.Matches("", addr, 0)   // addr's match list, 0 = the implementation's cap
```

Affinity, not trust: weights are -100..100, only reciprocity counts, and a negative
weight keeps somebody away. `ValidateScope`, `ValidateWeight`, `MutualOf` and `Vetoed`
are the rules every implementation shares.

Tags and profiles are not here: they are `p/moul/affinity/rich`, its own package, so a
profile field never changes this one. The implementation is `p/moul/affinity/graph`; the realms are under `r/moul/affinity`.
[DESIGN.md](./DESIGN.md) has the Gale-Shapley analysis, the model, the storage
measurements and the upgrade paths.
