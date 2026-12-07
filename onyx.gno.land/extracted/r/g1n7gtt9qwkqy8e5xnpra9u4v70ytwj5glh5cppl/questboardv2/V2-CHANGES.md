# QuestBoard v2 — what changed and why

v2 is v1 plus the fixes for the two findings from the 2026-12-07
full-arsenal self-audit (Tavily research arm + Firecrawl arm, both
verified against the v1 code; Coarena/Packet passes produced no usable
output that night and were not relied on). Everything else — function
signatures, authorization model, escaping, event style, storage layout —
is unchanged from v1.

Package path (when deployed): `gno.land/r/g1n7gtt9qwkqy8e5xnpra9u4v70ytwj5glh5cppl/questboardv2`
(package name `questboardv2` = last path element, per the GPAS rule).

## Fix 1 — Submitted bounties can no longer be stranded by a silent poster

**Finding (audit candidate 1 / checklist E4, FOUND):** in v1, once a
worker submitted work, the only exits were poster actions (`Approve`, or
`Reject` which after the deadline refunds the *poster* in full).
`RefundExpired` explicitly excludes Submitted bounties. A poster who
simply never acted locked the escrow **indefinitely** — the classic
escrow griefing/stranding pattern. The worker bore 100% of
poster-liveness risk.

**Fix:** new public function `ResolveSubmitted(id)`:

- Callable by the **worker only**.
- Valid only when `status == Submitted` **and**
  `chainHeight > deadline + GraceBlocks`.
- Effect: status is set to `Completed` **before** the payout (same
  terminal-status-first pattern as v1's other paying transitions), then
  the escrow pays the worker in full, and a `Resolved` event is emitted
  (`reason: poster-inactive-after-grace`).

Rationale: the work was submitted *before* the deadline (enforced by
Fix 2). The poster had the entire working window plus the grace window
to reject it; silence past that point settles in the worker's favor.

**`GraceBlocks = 100_000` blocks** (named constant in the realm). At
Onyx block times that is on the order of days — far longer than any
responsive poster needs to review a submission, short enough that a
worker's pay is never locked up indefinitely. The value is a deliberate
policy choice, documented here and in the realm source, not a magic
number.

## Fix 2 — SubmitWork now enforces the deadline

**Finding (audit low):** v1's `SubmitWork` had no deadline check — work
could be submitted after the deadline while a bounty sat in Claimed, and
late submissions raced `RefundExpired`.

**Fix:** `SubmitWork` reverts when `chainHeight > deadline`
("questboard: work must be submitted by the deadline"). This applies to
re-submissions too. Together with Fix 1 this makes the timeline clean:

- by the deadline: worker must have submitted;
- deadline → deadline + GraceBlocks: poster reviews (Approve / Reject);
- after deadline + GraceBlocks: a still-Submitted bounty is settled by
  the worker via `ResolveSubmitted`; a still-Open/Claimed bounty is
  refunded to the poster via `RefundExpired` (unchanged from v1).

## Deferred — NOT in v2

**Storage migration `map` → `avl.Tree` (audit candidate 2).** The
official-docs-backed finding stands: the single global map re-persists
on every write, so write cost grows linearly with total bounties
(crossover vs `avl.Tree` ≈ 250–300 entries). It is a scalability/gas
concern, not a correctness or funds-safety bug, and at hackathon demo
scale (a handful of bounties) it has no visible effect. Migrating the
storage layout is a larger change that would invalidate the v1-proven
code path, so it is deliberately deferred to a v3 if the board ever
targets real volume — recorded here so the deferral is a conscious
decision, not an oversight.

**Claim squatting (audit note 3, low/design)** is likewise unchanged:
first-come `Claim` with no release is a liveness nit with no value
extraction; the deadline + `RefundExpired` path already bounds the
damage (a squatted bounty refunds the poster at its deadline).

## Verification

- `gno test ./...` — **14/14 PASS**: all 8 v1 tests unchanged and green,
  plus 6 new tests: ResolveSubmitted pays the worker after grace;
  ResolveSubmitted reverts before grace (both pre-deadline and inside
  the grace window); ResolveSubmitted reverts for non-workers (poster
  and third party); ResolveSubmitted reverts when not Submitted;
  SubmitWork after the deadline reverts; poster Reject inside the window
  still works (and blocks Resolve, redo pays).
- Local gnodev demo (`local_demo.sh`, log
  `local_demo_v2_2026-12-07.log`): the full v1 flow runs end-to-end on
  v2 — post 5 GNOT → claim → submit → approve → worker balance
  200,000,000 → 202,986,200 ugnot (+5 GNOT escrow minus the worker's own
  fees), BountyInfo = completed, board renders Completed (1). Identical
  arithmetic to the v1 demo.
