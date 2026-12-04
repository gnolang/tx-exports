# Quest Board

An on-chain quest board for Gno.land with GNOT escrow, built for the
Gnome Tavern Hackathon.

Post a quest with a GNOT reward, let a hunter claim it, review their proof,
and pay out on approval — all enforced by a single Gno realm
(`gno.land/r/golem/questboard`). The board, quest pages, and leaderboard are
rendered on gnoweb by the realm itself.

## How it works

1. **Post** — `PostQuest(title, description)` with ugnot attached (`-send`).
   The coins are escrowed by the realm; the reward is exactly the amount sent.
2. **Claim** — `ClaimQuest(id)`. One claimer per quest; posters can't claim
   their own quest.
3. **Prove** — `SubmitProof(id, proof)` with a link or text describing the work.
4. **Approve / reject** — the poster calls `ApproveQuest(id)` to pay the
   escrow to the claimer, or `RejectQuest(id)` to return the quest to the board.
5. **Escalate** — if the poster doesn't review within 7 days of proof
   submission, the claimer calls `EscalateQuest(id)` and collects the escrow
   (silence = acceptance). No funds can be locked forever by an absent poster.
6. **Cancel** — while a quest is unclaimed, the poster can `CancelQuest(id)`
   for a full refund.

Every completion updates the on-chain leaderboard (quests completed + total
GNOT earned per hunter). All amounts are `int64` ugnot — no floats touch money.

## Architecture

| File | Purpose |
|---|---|
| `questboard.gno` | Realm state (quests + leaderboard in AVL trees), escrow logic, all entry points, events |
| `render.gno` | gnoweb pages: board (`""`), quest detail (`quest/<id>`), leaderboard (`leaderboard`) |
| `questboard_test.gno` | Unit tests: payout flow, cancel refund, double-claim prevention, unauthorized approval, reject/re-claim, escalation after the review period |

Security notes:

- `PostQuest` only accepts direct user calls (`maketx call`), so
  `OriginSend()` always describes coins that really landed in the realm —
  an intermediate realm or `maketx run` envelope can't fake a reward and
  drain pre-existing escrow.
- Payouts use `banker.BankerTypeRealmSend` from the realm address, and every
  state transition checks both status and caller before moving coins.
- A quest's escrow is paid exactly once: completion is a terminal state, and
  cancel is only possible before any claim.

## Run it locally

```bash
# toolchain: gno, gnokey, gnodev (see SETUP.md)
gno test ./...            # unit tests
gnodev                    # local node + gnoweb at http://127.0.0.1:8888
```

With gnodev running, the realm is available at
`http://127.0.0.1:8888/r/golem/questboard` and quests can be driven with
`gnokey maketx call` (see SETUP.md for the full local demo transcript).

## Status

Hackathon entry in progress: realm + tests + local demo done; Onyx testnet
deployment next.
