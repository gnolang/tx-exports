# DoraHacks Submission — Paste-Ready Text

Hackathon: Gnome Tavern (Gno.land) — https://dorahacks.io/hackathon/gnome-tavern/detail
Deadline: **18 Dec 2026, 01:00 UTC (08:00 WIB)**.
Replace every `<...>` placeholder before submitting. Do not submit with
placeholders, and do not claim the testnet deployment until the realm
link below actually loads.

---

## Project name

Arisan Circle

## Tagline / one-liner

On-chain rotating savings circles (arisan) on Gno.land — the realm holds
the pot and runs the draw, so no organizer has to be trusted with the money.

## Description

An arisan is a rotating savings club (ROSCA) found across Indonesia and
worldwide: a fixed group contributes the same amount every round, each
round the whole pot goes to one member chosen by draw, and every member
wins exactly once. Traditionally a trusted organizer holds the money and
runs the draw (*kocok arisan*). Arisan Circle moves both jobs into a Gno
realm.

**How it works**

1. Organizer creates a circle (`CreateCircle`): name, contribution per
   round (0.001–1,000,000 GNOT), max members (2–50). Organizer is the
   first member.
2. Members join (`JoinCircle`) while the circle is open — duplicates,
   full circles, and joining after start are rejected.
3. Organizer starts (`StartCircle`): membership locks and the draw seed
   is fixed from the final member list, so nobody can rig the order
   afterwards.
4. Every member contributes each round (`Contribute`) with exactly the
   contribution attached in test-GNOT. Wrong amount, double payment, and
   non-member payment revert. The pot sits in the realm, never with the
   organizer.
5. Once all have paid, anyone calls `DrawWinner`: the winner is picked
   deterministically among members who have not won yet and is paid the
   full pot (contribution × members) immediately via `chain/banker`.
6. Rounds repeat until every member has won once.

If a member stops paying mid-circle, the organizer can cancel: the
current incomplete round is refunded in full to its payers, completed
rounds stand, and a fully-paid round cannot be cancelled (it must be
drawn).

**Technical notes**

- Single Gno realm package, stdlib only (`chain`, `chain/banker`,
  `chain/runtime`, `chain/runtime/unsafe`). No frontend server — the
  realm's `Render()` pages list circles and show per-circle members,
  paid status, winners, and payouts.
- Payable entry points require a direct user call
  (`cur.Previous().IsUserCall()`) before reading `unsafe.OriginSend()`,
  so credited contributions are coins the realm actually received.
  Non-payable entry points reject attached coins so nothing is stranded.
- 14 unit tests pass (`gno test . -v`, gno v1.8.1): full 3-member
  lifecycle with balance assertions, all validation/rule rejections,
  cancel-and-refund, multi-circle independence, Render output.
- Honest trade-off: the draw is deterministic pseudo-randomness seeded
  at start. The winning order is provably fixed and unriggable after
  start, but also computable in advance — it is not a VRF and is not
  suitable for gambling. Commit-reveal/VRF draw and per-round deadlines
  are the v2 roadmap.

## Links

- **GitHub repo:** https://github.com/wenwijaya/arisan-circle
- **Live testnet realm (Onyx):** <PASTE REALM URL AFTER DEPLOY —
  expected: https://onyx.testnets.gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle>
- **Deployment tx:** <PASTE TX HASH AFTER DEPLOY>
- **Demo video (≤ 3 min):** <PASTE YOUTUBE LINK AFTER UPLOAD>

## Deployment status (honest, update before submitting)

<CHOOSE ONE AND DELETE THE OTHER>

Option A (deployed): "Deployed on the Onyx testnet (chain `onyx-1`) at
the realm link above. Demo circle #1 (`Keluarga`, 0.5 GNOT/round,
3 members) was run end-to-end on testnet as shown in the video."

Option B (not yet deployed): "Code complete with 14/14 tests passing and
local `gnodev` verified. Testnet deployment is pending the faucet
hCaptcha funding step for deployer
`g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d`; the exact deploy commands are
in the README. The demo video shows the local devnet."

## Team

Solo builder: wenwijaya (Indonesia). Built during the hackathon window
with AI assistance for code and documentation; all logic is in the
public repo with tests.

## What was built during the hackathon

Everything: the realm (`arisancircle.gno`, `render.gno`), the 14-test
suite, README/deployment docs, and the demo. No pre-existing project was
reused; the only dependencies are the Gno standard library.
