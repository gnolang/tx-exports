# affinity example: snapshot

A contest that pins generation 1 when it is deployed (`Snapshot` from its `init`) and
scores against the pin, so nothing declared afterwards moves its standings. The pin
lives inside generation 1, capped and droppable by its owner; DESIGN.md explains why a
caller-held pin was measured and rejected.
