# Round Table

On-chain arisan (rotating savings circles) on Gno.land — built for the
**Gnome Tavern Hackathon** (deadline 18 Dec 2026).

## What is an arisan?

An arisan is a rotating savings circle, a social-finance tradition across
Indonesia: a group of N people each contribute a fixed amount every round;
each round the whole pot goes to one member, rotating until everyone has
received it once. Round Table puts that circle on-chain: the realm holds
the pot in native GNOT, enforces who paid and whose turn it is, and renders
the circle's state on gnoweb.

## How it works

1. `CreateCircle(contribution)` — open a circle; creator is member #1.
2. `JoinCircle(id)` — members join until the circle is full.
3. `Contribute(id)` — every member pays the fixed contribution per round.
4. `PayoutRound(id)` — once all paid, the pot goes to this round's
   recipient and the round advances. After the last round the circle is
   complete.

## Rules the realm enforces

- The pot always equals the fixed contribution times the number of members.
- Every member receives the pot exactly once per circle.
- Payout only happens after every member has paid that round.
- Only members can contribute; double payment in a round is rejected, and
  the sent amount must match the contribution exactly.
- State is updated before any coins leave the realm.

## Status

- [x] Toolchain + dev wallet + deploy-path smoke test (30 Nov 2026)
- [x] Realm implementation + tests (5 Dec 2026, all tests green: full cycle,
  double contribution, early payout, non-member, wrong amount, join rules)
- [ ] Deploy to Onyx testnet + full-cycle demo run
- [ ] Demo video (14–15 Dec)
- [ ] DoraHacks submission (16–17 Dec)

## Deployed realm

_TBD — Onyx testnet (`onyx-1`), realm path `gno.land/r/<addr>/roundtable`._

## Development

```bash
gno fmt .
gno test .
gnodev .   # local chain + web UI
```
