# Guild4 Migration Plan

## Why guild4 exists

Guild3 (`gno.land/r/nym-sheik001/guild3`) is the production realm. Its source
does not import the Governance Library (`gno.land/p/nym-sheik001/governance/v1`),
which is deployed and verified but unused. A realm's path is immutable, so
guild3 cannot be updated in place. Guild4 (`gno.land/r/nym-sheik001/guild4`)
is a new realm with the same rules, importing and using the Governance Library.

Guild3 stays deployed and readable. Nothing about guild3 is changed, redeployed,
or deleted by this migration.

## Guild3 persistent state model

All state lives in the realm's own storage. Nothing is shared with another realm.

| Storage | Key | Value | Purpose |
|---|---|---|---|
| `members` (AVL) | address | `*Member` {Addr, JoinedAt, Active, VouchesGiven} | Member records |
| `memberCount` (int64) | — | active members only | Quorum base |
| `foundingDone` (bool) | — | true once 3 founders are in; never reset | Founding phase gate |
| `applicants` (AVL) | address | `*Applicant` {Addr, Gen, Vouchers, Admitted} | Pending applications |
| `vouchKeys` (AVL) | `"<applicant>\|<gen>\|<voucher>"` | `true` | One vouch per voucher per application generation |
| `proposals` (AVL) | proposal ID (string) | `*Proposal` {ID, Kind, Title, Desc, Proposer, Recipient, Amount, YesVotes, NoVotes, Deadline, Executed, Cancelled, BountyID} | Proposals |
| `votes` (AVL) | `"<proposalID>\|<address>"` | `true` (yes) or `false` (no) | One vote per member per proposal |
| `bounties` (AVL) | bounty ID (string) | `*Bounty` {ID, Title, Desc, Reward, Poster, Claimer, Submission, State, PayoutProposal} | Bounties |
| `nextID` (int64) | — | next proposal number | Proposal ID counter |
| `nextBountyID` (int64) | — | next bounty number | Bounty ID counter |
| Treasury (banker) | realm address | ugnot balance | Funds held by the realm |

Configuration is hardcoded constants, not stored state: `votingPeriodBlocks`
1000, `minQuorum` 2, `quorumPercent` 40, `maxOpenPerMember` 5, `bootstrapMembers`
3, `vouchesNeeded` 2, `maxVouchesGiven` 5.

## Current guild3 state (snapshot 2026-12-04 ~09:33 WAT)

This snapshot is for planning only. Re-verify every value at migration time.

- **5 active members**: alice, bob, carol, dave, tester.
- **1 pending applicant**: deployer, 0/2 vouches.
- **6 proposals**: #1 executed (signal), #2 executed (bounty payout), #3 failed
  (quorum not reached), #4 failed (quorum not reached), #5 open (Stage A test
  signal, deadline 1615532), #6 open (Stage A test payout, 100 ugnot to carol,
  deadline 1615533).
- **2 bounties**: #1 paid (1000 ugnot to carol), #2 payout-pending (500 ugnot
  to tester; its payout proposal #4 failed, so the bounty cannot be paid
  through #4).
- **Treasury**: 9,000 ugnot (last verified after bounty #1 paid out 1,000).
  Re-verify via the realm banker before any fund movement.

## What can and cannot transfer

Gno realm state does **not** transfer between realm paths. Guild4 starts
empty. There is no automatic inheritance of members, proposals, votes,
bounties, or treasury. Any claim that guild4 "inherits" guild3's state is
false.

### Safely exportable / reconstructable (read-only, from guild3's Render)

These records can be read from guild3 and re-created in guild4 by the same
people, in the same order, with the same content:

- **Member identities**: the 5 member addresses. They re-join guild4 through
  the normal founding / vouch flow (see below). Their `JoinedAt` block heights
  will be new (the height at which they join guild4), not the guild3 heights.
  This is a known, accepted difference.
- **Proposal history**: titles, kinds, proposers, recipients, amounts, vote
  tallies, and outcomes. These are preserved as a record in guild3 (which stays
  deployed and readable) and can be re-posted in guild4 if the guild wants a
  copy. Proposal IDs will match only if proposals are re-created in the same
  order starting from an empty guild4 (`nextID` starts at 0 in both realms).
- **Bounty history**: titles, posters, rewards, claimers, submissions, and
  states. Same caveat as proposals: re-creation is manual and IDs match only
  if created in the same order.

### Records requiring explicit migration (human action, not automatic)

- **Membership**: guild4's founding phase requires 3 founders to call `Join`.
  The same 3 founder addresses (alice, bob, carol) should join first, in any
  order. After founding, dave and tester apply and receive 2 vouches each from
  active members, exactly as they did in guild3. The deployer's pending
  application does **not** carry over; the deployer must re-apply in guild4 if
  they want membership.
- **Open proposals (#5, #6)**: these must be resolved in guild3 before cutover
  (see "Freeze and coordination"). They cannot be moved. If the guild wants
  equivalent proposals in guild4, members re-propose them there.
- **Bounty #2 (payout-pending, 500 ugnot)**: this is an outstanding obligation
  in guild3. Its payout proposal #4 failed, so it cannot be paid through #4.
  Before cutover, the guild must either (a) request a new payout proposal for
  bounty #2 in guild3, vote it through, and execute it, or (b) explicitly
  decide the bounty will not be paid and cancel/reopen it in guild3. Do not
  leave a payout-pending bounty unresolved when cutting over.
- **Treasury (9,000 ugnot)**: the funds stay in guild3's realm address. They
  do **not** move automatically. To fund guild4, a guild3 payout proposal must
  be created, voted on, and executed, sending the desired amount from guild3's
  treasury to guild4's treasury address. This is a governance decision requiring
  quorum and a strict majority in guild3. The amount and the guild4 treasury
  address must be stated explicitly in the proposal. Do not move funds without
  a passed guild3 proposal.

### What is NOT preserved

- `JoinedAt` block heights (new heights in guild4).
- `VouchesGiven` counts (reset to 0 in guild4; members start fresh).
- Vote records for historical proposals (guild3's `votes` tree is not copied;
  historical votes remain readable in guild3's state via its own queries).
- Proposal deadlines (new deadlines are computed from guild4's chain height at
  creation).
- The deployer's pending application and its 0/2 vouch count.

## Verification before frontend cutover

Do not switch the frontend to guild4 until every check passes:

1. **Guild4 deploys cleanly**: `addpkg` succeeds, the package is queryable
   via `qfile`, and `Render` returns the empty-guild template.
2. **Library integration is live**: `qeval` on guild4's `quorumNeeded` (via
   Render) shows the same quorum as guild3 for the same member count.
3. **Founders re-joined**: guild4's Render lists alice, bob, carol as active
   members, `memberCount` is 3, `foundingDone` is true.
4. **Remaining members admitted**: dave and tester are active members in
   guild4 after Apply + 2 vouches each.
5. **Guild3 obligations settled**: no open proposals in guild3 (#5 and #6
   resolved), bounty #2 resolved (paid or explicitly not paid), and the
   treasury transfer (if any) is confirmed on-chain.
6. **Guild4 treasury funded**: the guild4 realm address holds the expected
   ugnot balance (verified via the banker, not assumed).
7. **Test proposals pass**: a signal proposal in guild4 is created, voted on
   by 2 members, and executes (or fails as expected) with the same rules as
   guild3.
8. **Frontend preview works**: the app renders guild4 data correctly when
   pointed at guild4 (via the realm selector, not by changing production
   config).

## Freeze and coordination during migration

- **Freeze new proposals and bounties in guild3** once the migration window
  opens. Announce the freeze to all members. This prevents new obligations
  from appearing while state is being reconciled.
- **Freeze membership changes in guild3** (no new Apply/Vouch/Join/Leave)
  during the window, so the member list being re-created in guild4 does not
  change mid-migration.
- **Resolve open proposals #5 and #6** in guild3 before cutover. Let them
  expire (they will fail quorum) or vote on them. Do not leave them open.
- **Resolve bounty #2** in guild3 before cutover (see above).
- **Treasury transfer is a single, explicit guild3 proposal.** Do not split it
  into multiple transfers without a vote on each.
- **Frontend cutover is a separate, later step** after all on-chain checks
  pass. Do not cut over while any check is open.

## If migration or verification fails

- **Guild4 deployment fails**: guild3 is untouched. Fix the guild4 code,
  re-test locally, and redeploy guild4 (it is a new path; a failed addpkg does
  not affect guild3). Do not retry a failed deployment by modifying guild3.
- **Membership re-creation fails**: stop. Diagnose the failing call (e.g. a
  vouch limit, a founding-phase issue). Guild3 remains the production realm.
  Do not force membership by editing guild4 state directly (there is no such
  mechanism; state is only changed through realm functions).
- **Treasury transfer fails or is rejected**: the funds stay in guild3. Guild3
  remains production. Re-propose the transfer with a corrected amount or
  address. Never move funds outside a passed guild3 proposal.
- **Verification check fails**: do not cut over. The frontend stays on guild3.
  Document the failing check, fix the cause, and re-run the full checklist.
- **Rollback**: the frontend's production config stays on guild3 until cutover
  is confirmed. If cutover has happened and a problem is found, revert the
  frontend config to guild3. Guild3's state was never deleted, so rolling back
  the frontend restores the previous production behavior. Guild4 remains
  deployed but unused; its state can be left as-is or re-created later.

## Limitation (stated plainly)

There is **no automated, trustless state migration** in this milestone. Guild4
starts empty and is populated by the same people repeating the same actions
they performed in guild3 (Join, Apply, Vouch, Propose). This is deliberate:
an admin-only import function that accepts arbitrary state would be a larger
attack surface than the migration it enables, and it cannot be audited as
thoroughly in this milestone. If a future milestone needs a programmatic
import, it must be designed as a separate, explicitly authorized, validated
import workflow with duplicate prevention and total reconciliation — not
bolted onto guild4's normal operations.

Do not deploy an empty guild4 and describe it as a migrated production realm.
Guild4 is a new realm with identical rules; it becomes production only after
the membership, obligations, and treasury steps above are completed and
verified.
