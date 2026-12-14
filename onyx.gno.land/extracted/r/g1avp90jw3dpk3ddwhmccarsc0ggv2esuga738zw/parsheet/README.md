# ParSheet — Slot Math Registry & Audit Escrow

Publish a slot game's full math spec (reel-strip symbol counts + paytable);
this realm recomputes the **exact RTP, hit frequency, max payout and
variance on-chain** and publicly flags any claimed RTP that does not match
the math (tolerance 0.50 percentage points). Entries are immutable —
corrections are new versions linked to their parent.

Anyone can escrow ugnot as an **audit bounty** for a registered game. An
independent auditor (not the funder, not the publisher) submits a verdict
(`match` / `mismatch` / `unsafe`) with a report URI + SHA-256 hash. The
funder approves payment, or stays silent and the auditor claims after a
7-day review window. No audit before the deadline → funder refunds.

Built for the **Gnome Tavern Hackathon** (DoraHacks × Gno.land).
Source, tests, demo and full docs: https://github.com/Sungkono12/gnome-tavern-parsheet

## Spec encoding

- `reels`: per-reel symbol counts, reels separated by `;`
  e.g. `1,2,3,6,8;1,2,4,6,7;1,3,3,5,8` (3 reels, 20 stops each, 5 symbols)
- `pay3`: 3-of-a-kind payout multiples per symbol, e.g. `500,80,30,10,4`
- `pay2`: exactly-one-pair payout multiples, e.g. `0,0,0,1,0` (or `""`)

That example computes to **93.90% RTP**, 25.71% hit frequency, 8000
combinations — check it yourself with `ComputeMathPreview`.

## Functions

`RegisterGame`, `ComputeMathPreview`, `Attest`, `FundAudit` (payable,
`-send <amount>ugnot`), `SubmitAudit`, `ApproveAudit`, `ClaimAfterReview`,
`RefundAudit`, `GameCount`, `EscrowCount`, `GetGame`, `GetEscrow`.
Render paths: `` (board), `game/<id>`, `escrow/<id>`, `help`.
