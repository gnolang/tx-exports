# affinity example: hackathon teams

A realm that imports the canonical graph and uses it in its own scope. It runs a child
graph over `hackathon:` attached to generation 1 (it owns that scope and reads every
other one live); its clusters weigh a tie half after a week instead of the graph's 90
days.

- `Join`, `Leave`: at most 32 participants. The organizer (the deployer) may `Kick` one
  and start a `NewRound` with an empty roster.
- `Set(to, weight)`, `Propose(to)`, `Unmatch`, `Refresh`: the graph's own calls, in
  `hackathon:` only, between participants (removing an edge works toward anybody).
- `Teams()` proposes teams of at most 4. Groups grow pair by pair: matched pairs first,
  then every tie, strongest first, as far as the team size allows. A pair's affinity is
  its mutual in `hackathon:`, else its global mutual, so people who already like each
  other start together. Clusters only break ties when the rest is seated. Never two
  people when either keeps the other away, in `hackathon:` or in the global graph. A pair
  is split only by a veto, or when one of the two is matched or tied at least as strongly
  inside their own team: the live onyx-1 run put a weak bridge before the strongest pair,
  which seating by cluster first allowed. The price: a group is never broken up to fill
  a team, so there can be more, smaller teams than people/4 (two triangles and a pair
  make 3 + 3 + 2). `Build(reader, scope, people, k)` is the same over any
  `affinity.Reader`.
- `Reparent()`: anybody, once generation 1 is paused and its heir registered, so the
  global vetoes keep counting.

Render shows the proposed teams with their cohesion (summed affinity) and
matched pairs. Private: nothing imports it, so a fix redeploys it in place. Map of the
chain: [`../../README.md`](../../README.md).
