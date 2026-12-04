# Guild integration — governance/v1

This document maps the Guild realm's existing deterministic
calculations to the governance library and records the integration
status. It is the authoritative record of what Guild uses, what it
does not, and why.

## Status: PENDING — library not yet deployed

Guild does **not** import `gno.land/p/nym-sheik001/governance/v1` yet.
The library is written and tested locally, but it is not published
on-chain. Guild cannot import a package that does not exist on-chain,
and introducing the import now would break the realm (the import
would fail to resolve at deploy time and the realm could not be
re-deployed). The integration below is therefore a documented pending
step, to be applied after the library is published.

Do not add the import until the package is deployed and its path is
verified on Onyx.

## What can be replaced

Guild's configuration (unchanged by the integration):

- `quorumPercent = 40`
- `minQuorum = 2`
- `votingPeriodBlocks = 1000`

### 1. `quorumNeeded()` — replaceable, exact behavior

Current code (`guild3/guild3.gno`, line 168):

```go
func quorumNeeded() int64 {
	q := (memberCount*quorumPercent + 99) / 100
	if q < minQuorum {
		q = minQuorum
	}
	return q
}
```

Replacement:

```go
func quorumNeeded() int64 {
	return governance.QuorumNeeded(memberCount, quorumPercent, minQuorum)
}
```

The library function is the same formula with the same inputs, so the
result is identical for every member count. No test changes. This also
covers the Render quorum line (line 627), which calls `quorumNeeded()`.

### 2. `statusOf(p)` — replaceable, exact behavior

Current code (`guild3/guild3.gno`, line 243):

```go
func statusOf(p *Proposal) string {
	switch {
	case p.Cancelled:
		return "cancelled"
	case p.Executed:
		return "executed"
	case runtime.ChainHeight() <= p.Deadline:
		return "open"
	case p.YesVotes+p.NoVotes < quorumNeeded():
		return "failed (quorum not reached)"
	case p.YesVotes <= p.NoVotes:
		return "failed (rejected)"
	default:
		return "passed (ready to execute)"
	}
}
```

Replacement:

```go
func statusOf(p *Proposal) string {
	return governance.Status(p.Cancelled, p.Executed, p.Deadline,
		runtime.ChainHeight(), p.YesVotes, p.NoVotes, quorumNeeded())
}
```

The library returns the same six strings in the same check order, so
the status shown in Render and returned by any caller is unchanged.
No test changes.

### 3. `Execute` quorum and majority checks — keep as-is

Current code (`guild3/guild3.gno`, lines 461–466):

```go
if p.YesVotes+p.NoVotes < quorumNeeded() {
	panic("quorum not reached")
}
if p.YesVotes <= p.NoVotes {
	panic("proposal did not pass")
}
```

These two checks are **not** replaced, deliberately. The library's
`Outcome` returns the reason `"rejected"` for the majority failure,
but Guild's tests assert the exact panic message `"proposal did not
pass"` (`guild3_test.gno`, line 123) and the on-chain error message
users see would change. Replacing the checks would either break that
test or require changing the library's reason string to a
Guild-specific message, which would make the library less reusable.
The two checks are already minimal and clear, so they stay explicit.

## What is NOT changed by the integration

- The external realm API (function names, signatures, and behavior).
- Membership, voting, and proposal storage.
- Treasury and payout validation (including the
  `treasury balance too low` check in `Execute`).
- All authorization checks (member-only actions, vouch rules, the
  two-vouch admission rule, the 5-open-proposals-per-member cap).
- The 1,000-block voting window, quorum rules, and execute-once rule.
- Error messages and their exact wording.

## Integration procedure (after publication)

1. Verify the package is live on Onyx at
   `gno.land/p/nym-sheik001/governance/v1` (query its Render or
   qrender; it should resolve without error).
2. In `guild3/guild3.gno`, add the import:
   `"gno.land/p/nym-sheik001/governance/v1"`.
3. Replace `quorumNeeded()` and `statusOf(p)` as shown above.
4. Run `gno test ./guild3` — all 31 existing tests must pass
   unchanged, with no test edits.
5. Run `gno lint ./guild3` and `gno fmt ./guild3`.
6. Deploy the updated realm as a new realm version (a realm's path
   is immutable, so this means deploying `guild4` under a new path
   and updating the frontend config — it is not a free in-place
   upgrade). This is a separate decision and is out of scope for
   Stage B1.
7. Update this document to record the integration as live, with the
   new realm path and the deployment transaction.

## Why Guild keeps its own storage

The library is stateless by design. It computes quorum, outcome, and
status from inputs the caller supplies. Guild's members, proposals,
votes, and treasury live in the realm's own storage, under the
realm's authorization rules. That split is intentional: the library
is reusable because it knows nothing about Guild, and Guild is safe
because the library cannot touch its state.
