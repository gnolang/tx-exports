# 🍺 Payout Tavern

Milestone escrow for creator bounties on Gno.land — built for the
**Gnome Tavern Hackathon** (DoraHacks, submissions close 18 Dec 2026 01:00 UTC).

A poster locks ugnot across 1–5 weighted milestones (`"50,30,20"` =
Draft/Revision/Publish). A hunter claims, optionally sets a collaborator
split (editor/thumbnail, max 50%), and submits proof per milestone. The
poster scores each proof 0–100: pass (60+) pays score% split
hunter/collaborator with the remainder refunded; below 60 rejects (max 3
rounds, then the milestone refunds). If the poster goes silent past the
review window, anyone can `AutoRelease` the full milestone. Every payout
writes portable on-chain reputation (`ReputationOf` / `Leaderboard`).

- Board: Render `/` · bounty: `bounty/<id>` · ranking: `leaderboard` · how: `help`
- Flow: `CreateBounty` (+send ugnot) → `ClaimBounty` → `SetSplit` →
  `SubmitProof` → `Review` / `AutoRelease`; exits: `CancelBounty`,
  `ReclaimExpired`.
- Security: direct-user-call + OriginSend payment check, real-balance
  escrow verification, effects before payouts, official markdown sanitizer
  in Render, caps on every input.
- Tests: 10 unit + 3 filetests (happy path with exact balances,
  3-rejection refund + auto-release, cancel/reclaim) — `gno test ./...`.
