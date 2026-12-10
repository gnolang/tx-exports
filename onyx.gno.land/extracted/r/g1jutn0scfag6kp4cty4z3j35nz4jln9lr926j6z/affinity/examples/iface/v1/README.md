# affinity example: iface

A team builder that imports only the `p/moul/affinity` interface package. `Teams` and
`RenderTeams` take any `affinity.Reader` (generation 1, generation 2, a scoped copy, or a
foreign implementation, as its own test does) and form teams that keep clusters
together, maximise mutual affinity and never seat two people together when either keeps
the other away. It holds no state.
