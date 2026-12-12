# affinity example: iface

A team builder that imports only the `p/moul/affinity` interface package and the team
builder over it, [`p/moul/affinity/teams`](../../../../../p/moul/affinity/teams/README.md),
which reads nothing but the interface either. `Teams` and `RenderTeams` take any
`affinity.Reader` (generation 1, generation 2, a scoped copy, or a foreign
implementation, as its own test does): matches and ties of mutual 50 or more stay
together, weaker ties only decide seating, so a strong pair is never split for a weak
bridge, and nobody sits with someone they keep away. With a `rich.Reader` it shows
interests next to each member. It holds no state.
