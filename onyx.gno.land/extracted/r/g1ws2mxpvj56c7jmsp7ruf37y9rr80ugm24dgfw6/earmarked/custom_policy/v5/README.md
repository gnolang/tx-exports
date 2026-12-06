# Add a micro-grant policy to Earmarked

This realm lets one designated approver award grants from a shared treasury. The treasury enforces the lane caps, holds the funds (native coins or GRC20), and pays recipients when they withdraw.

1. Copy this directory and set your versioned realm path in `gnomod.toml` (`custom_policy.gno` derives its own `realmPath` automatically via `unsafe.CurrentRealm().PkgPath()`). Publish it on a chain with `budget/v4` and `treasury/v5`.
2. As the sponsor (an EOA or DAO realm), call treasury `CreateProgram` to make a draft, or use an existing draft. Call `AddPolicy(programID, "micro-grants", policyPath, 1000000, 100000, false)` to give the lane a 1 GNOT period cap and a 0.10 GNOT per-grant cap. The lane honors the protected reserve floor.
3. As the same sponsor, call this realm's `Configure(programID, "micro-grants", approver)`. The realm registers itself against the pinned path and stores lane configuration in `p/nt/avl/v0` keyed by `(programID, lane)`, so the same realm can even power multiple lanes in one program. Once all lanes have registered, call treasury `Open(programID)` (or `OpenFromBanker` / `OpenToken`).
4. As the approver, call `ApproveGrant(programID, "micro-grants", recipient, amount, memo)`. It returns the assigned item ID. As the recipient, call treasury `Withdraw(programID, "micro-grants", itemID)`.

To implement a different approval rule, keep `RegisterPolicy(cross(cur), programID, lane)` in your sponsor setup. Call `Reserve(cross(cur), programID, lane, ...)` to start a hold and use its returned item ID to track decisions in your realm. Call `Approve`, `Reject`, or `Cancel` from the same realm before the deadline.
