# affinity/rich

The optional half of the affinity ABI: `rich.Reader` is an `affinity.Reader` that also
answers `Tags(scope, from, to)` (the context somebody attached to their edge) and
`Profile(addr)` (interests and a bio). It is its own package so a profile field never
bumps the base `p/moul/affinity` that every consumer depends on.

```go
if rr, ok := r.(rich.Reader); ok {
	if p, ok := rr.Profile(addr); ok { /* p.Interests, p.Bio (escape it) */ }
}
```

Implemented by `graph.Rich`; the second generation of the canonical graph,
`r/moul/affinity/gen2`, hands one out.
