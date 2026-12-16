# DoraHacks BUIDL submission draft — Tavern Quest Board

Fill-in draft for the Gnome Tavern hackathon BUIDL form. Replace every
`<...>` placeholder at submit time. Project name deliberately avoids the
"Gno" prefix per the rules.

## Project name

Tavern Quest Board

## Short description (one-liner)

An on-chain bounty board where quest bounties are escrowed in a Gno realm —
hunters get paid on proof, posters get refunded on expiry, and nobody can
hold the purse hostage.

## Long description

Bounties run on trust: pay upfront and the work may never arrive; work first
and the poster may never pay. Tavern Quest Board removes the trusted
intermediary. It is a single Gno realm that works like the notice board in a
tavern — except the coin purse pinned next to each quest is real.

A poster pins a quest (title, description, deadline) and escrows the bounty in
GNOT inside the realm in the same transaction. A hunter claims the quest, does
the work, and submits proof on-chain. The poster releases the escrow, or
rejects the proof with a reason and the hunter resubmits. The interesting part
is what happens when someone misbehaves or disappears:

- Poster silent after proof? Once the review window (a quarter of the quest
  duration, clamped to 60s–3 days) ends, anyone can trigger `ReleaseExpired`
  and the hunter is paid in full.
- Hunter never delivers? After the deadline, anyone can trigger
  `RefundExpired` and the bounty returns to the poster.
- Poster tries to cancel after a claim? Impossible — once claimed, the escrow
  is committed until the deadline rules settle it. Cancelling only works
  while a quest is unclaimed, with a full refund.

There is no admin, no fee, and no upgrade key. Caller identity always comes
from the realm context, the payment envelope is validated as a direct user
call carrying exactly one ugnot coin, payouts can only spend the realm's own
balance, and a lifetime accounting invariant
(`escrowed == paid + refunded + held`) holds at all times. User text is
length-capped and Markdown-escaped so quest titles cannot inject links into
the board.

The whole product is the realm: `Render()` draws the board (open quests,
work in progress, settled), a per-quest page, a hunter leaderboard ("Hall of
Hunters"), and a help page — so it is fully usable through gnoweb with zero
frontend. 10 unit tests cover the full lifecycle, both expiry paths,
reject/resubmit, abandon/reclaim, caller guards, the accounting invariant,
and render escaping.

## Links to fill at submit time

- Live realm (Onyx testnet): `https://onyx.testnets.gno.land/r/g16s34ztfp3lxeyj95zh6jugsf9vnllmsh2njc76/tavernquestboard`
- Public repo: `https://github.com/Abdul99090/tavern-quest-board`
- Demo video: `<video URL>`
- Example transactions (optional, if the form allows): quest posted `<tx>`,
  proof submitted `<tx>`, bounty released `<tx>`, expiry refund `<tx>`

## Judging criteria mapping

### Technical quality (40%)

- Complete escrow state machine (open → claimed → submitted → paid/refunded)
  with reject/resubmit and abandon/reclaim loops, in one dependency-free realm.
- Correct payment-envelope handling: direct-user-call check +
  `unsafe.OriginSend()` single-denom validation; non-payable calls reject
  coins so nothing strands outside escrow accounting.
- Payouts via `BankerTypeRealmSend` (realm can only spend its own purse);
  state updated before transfer, failed transfer aborts the transaction.
- Anti-hostage timeouts on both sides (`RefundExpired`, `ReleaseExpired`)
  with a duration-scaled review window — the core design problem of escrow,
  solved without an admin.
- Accounting invariant + events on every transition; input validation and
  Markdown-injection escaping in `Render()`.
- 10 passing `gno test` tests, `gno lint` clean, verified locally under
  `gnodev` (board renders, Actions forms generated from the realm API).

### User appeal (20%)

- Instantly legible: a quest board anyone can read in gnoweb, no wallet or
  frontend needed to browse open bounties.
- Real use beyond the demo: micro-bounties, community tasks, freelance
  escrow — anywhere "pay on proof" beats "trust me".
- Hunter leaderboard and per-quest pages make progress and reputation visible
  from realm state alone.

### Creativity (20%)

- The hackathon's own metaphor made literal: the tavern quest board, with a
  real escrow purse pinned to every notice.
- The twist is the symmetric anti-hostage design — most escrow demos protect
  one side; here both poster and hunter are protected from silence, and
  settlement can be triggered by anyone.

### Docs and demo (20%)

- README covers the problem, lifecycle diagram, function table, safety
  properties, local run (`gno test`, `gnodev`), Onyx deploy steps, and a
  2-minute demo walkthrough including the auto-refund safety net.
- In-realm `help` page explains the rules where users actually are.
- Demo video: post → claim → proof → release, then a 60-second quest
  auto-refunding, ending on the Hall of Hunters. `<video URL>`

## Team

Solo builder. `kemzie797b`

## Notes for the submitter (delete before submitting)

- Do not rename the project with a "Gno" prefix (rule).
- Submission must include: live testnet deployment link, public repo, README,
  demo video, short description — all covered above once placeholders are filled.
- Seed the deployed board before recording/submitting: at least one paid quest
  (so the Hall of Hunters is non-empty), one open quest, and one refunded
  quest, so judges see every state without transacting.
