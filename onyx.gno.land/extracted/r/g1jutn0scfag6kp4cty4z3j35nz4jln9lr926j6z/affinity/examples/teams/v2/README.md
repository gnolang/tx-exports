# affinity example: hackathon teams

A realm that imports the canonical graph and uses it in its own scope. It runs a child
graph over `hackathon:` attached to generation 1 (it owns that scope and reads every
other one live); its clusters weigh a tie half after a week instead of the graph's 90
days.

- `Join`, `Leave`: at most 32 participants. The organizer (the deployer) may `Kick` one
  and start a `NewRound` with an empty roster.
- `Set(to, weight)`, `Propose(to)`, `Unmatch`, `Refresh`: the graph's own calls, in
  `hackathon:` only, between participants (removing an edge works toward anybody).
- `Teams()` proposes teams of at most 4 with
  [`p/moul/affinity/teams`](../../../../../p/moul/affinity/teams/README.md), rule C:
  matched pairs and ties of mutual 50 or more stay together, weaker ties only decide
  seating among the places left. A pair's affinity is its mutual in `hackathon:`, else
  its global mutual, so people who already like each other start together. Never two
  people when either keeps the other away, in `hackathon:` or in the global graph. Two
  weak triangles and a weak pair make two teams of 4; two strong ones and a strong pair
  make 3 + 3 + 2, because a strong group is never broken up. `teams.Build(reader,
  scope, people, k)` is the same over any `affinity.Reader`.
- `Reparent()`: anybody, once generation 1 is paused and its heir registered, so the
  global vetoes keep counting.

Render shows the proposed teams with their cohesion (summed affinity) and
matched pairs. Private: nothing imports it, so a fix redeploys it in place. Map of the
chain: [`../../README.md`](../../README.md).
