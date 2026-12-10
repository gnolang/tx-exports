# affinity/page

An address's affinity page, rendered from any `affinity.Reader`: mutual ties, people
they may like, matches, what they declared, and a paged list of what others declared
about them. Every section is its own function (`Header`, `People`, `Suggested`,
`Matches`, `Declared`, `DeclaredAbout`), and `Address` is all of them, so a realm with
more to say composes its own sections between them.

```go
o := page.Options{Base: "/r/you/app", Actions: "gno.land/r/you/app", Scope: ""}
return page.Address(gen1.Reader(), o, addr)
```

A layout fix is a new version of this package; the graph's realms and data stay put.
Used by `r/moul/affinity/gen1`, `gen2` (which adds a profile section and tags) and
`examples/scoped`.
