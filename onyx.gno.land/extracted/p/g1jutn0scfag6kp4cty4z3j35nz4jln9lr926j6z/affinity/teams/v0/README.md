# affinity/teams

Proposes teams of at most `k` from any `affinity.Reader`: who likes whom becomes
groups, and two people who keep each other away (a negative edge either way, in the
scope or globally) never share one. A pure library on the ABI and nothing else, so it
runs over generation 1, generation 2, a scoped child graph or a foreign implementation.

```go
ts := teams.Build(gen1.Reader(), "hackathon:", people, 4)
i := teams.TeamOf(ts, someone) // -1 when not seated
```

**Rule C.** Only a match, or a tie of mutual affinity `Glue` (50) or more, glues two
people into the same team; a weaker tie only decides where somebody sits among the
places left. A pair's affinity is its mutual in the scope, else its global mutual.

- A pair at 50 or more is never split (for `k >= 2`), except by a veto or by a match or a
  tie at least as strong inside one of the two's own team.
- Weak ties grow groups only while they still pack into `len(people)/k` teams rounded
  up: two weak triangles and a weak pair make two teams of 4 for `k = 4`. Two strong
  triangles and a strong pair make 3 + 3 + 2, because breaking a strong group up is what
  the rule refuses, so the count is a target, not a bound. Seating tries for the fewest
  teams; vetoes can still force one more.
- Vetoes are read from `Out`: a foreign Reader must list every edge of a person there.
- Deterministic, at most `MaxPeople` (32) people, each read once.

Used by `r/moul/affinity/examples/teams` (a hackathon over its own scope) and
`r/moul/affinity/examples/iface` (any Reader it is handed). Design notes:
[`../DESIGN.md`](../DESIGN.md).
