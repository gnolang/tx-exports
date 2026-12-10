# affinity example: hackathon teams

A realm that imports the canonical graph and uses it in its own scope. It runs a child
graph over `hackathon:` attached to generation 1 (it owns that scope and reads every
other one live); its clusters weigh a tie half after a week instead of the graph's 90
days.

- `Join`, `Leave`: at most 32 participants. The organizer (the deployer) may `Kick` one
  and start a `NewRound` with an empty roster.
- `Set(to, weight)`, `Propose(to)`, `Unmatch`, `Refresh`: the graph's own calls, in
  `hackathon:` only, between participants (removing an edge works toward anybody).
- `Teams()` proposes teams of at most 4: matched pairs seated together first, strongest
  first, as far as the team size allows; then the graph's clusters, then mutual affinity;
  never two people when either keeps the other away, in `hackathon:` or in the global
  graph. `Build(reader, scope, people, k)` is the same over any `affinity.Reader`.
- `Reparent()`: anybody, once generation 1 is paused and its heir registered, so the
  global vetoes keep counting.

Render shows the proposed teams with their cohesion (summed mutual affinity) and
matched pairs. Private: nothing imports it, so a fix redeploys it in place. Map of the
chain: [`../../README.md`](../../README.md).
