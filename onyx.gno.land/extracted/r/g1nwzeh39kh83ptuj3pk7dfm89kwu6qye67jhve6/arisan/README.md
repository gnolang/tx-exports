# Arisan realm — v2 (hardened)

Rotating savings circle ("arisan") as a Gno realm: members contribute a
fixed amount of ugnot every round; each round one member who has not won
yet takes the whole pot; over the circle's life every member wins
exactly once.

v2 hardens the two fairness/liveness findings the M1 panel raised
against the deployed v1 (`../arisan-pa/`, still live and untouched):

- **H1 — winner-order steering (fixed):** v1 derived the winner from
  the settle block height, which anyone could precompute. v2 uses
  commit–reveal: contributions carry a sha256 commitment of a secret;
  after everyone pays, everyone reveals; the winner seed is the sha256
  of all revealed secrets. Settle timing no longer influences the
  outcome at all.
- **H2 — permanent stall (fixed):** each phase of a round has a
  600-block deadline. `ExpireRound` kicks members who fail to
  contribute (resp. reveal) in time, refunds the stalled round's
  contributions in full, and restarts the round with the remaining
  members (circle cancels if fewer than 2 remain).
- **Minor:** foreign denoms sent with a contribution are now rejected
  outright instead of being silently trapped in the realm.

See `../M2-LOG.md` for the full record (tests, panel, deployment,
on-chain demo run).
