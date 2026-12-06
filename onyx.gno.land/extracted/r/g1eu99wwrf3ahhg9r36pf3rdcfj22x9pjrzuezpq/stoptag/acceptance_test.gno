package stoptag

import "testing"

// Acceptance scenarios: the at-least-12 required Gno tests, plus gas
// measurement and the Day 6 hardening checks. Each one is a named stub that
// documents the expected behavior and skips until the entry points it needs
// are implemented. To implement one: delete the t.Skip line, start from
// setupScenario(cur), and assert every "Expect" line, using exact errors:
//
//	testing.SetRealm(testing.NewUserRealm(tStranger))
//	uassert.AbortsWithMessage(t, cur, ErrNotBorrower.Error(), func() {
//		Return(cross(cur), testLabel, 2)
//	})
//
// Notation: "rev N" is the asset revision. setupScenario leaves testLabel
// AVAILABLE at rev 1 with tDesk, tMaintainer and tInspector granted, and every
// accepted call returns the new revision. "Unchanged" means StatusOf,
// RevisionOf and len(History) are the same before and after the rejected call.

// 01. Normal issue and return (Day 3).
//
// Steps: tDesk Issue(rev 1, borrower tBorrower) returns 2; tBorrower
// Return(rev 2) returns 3.
// Expect: after Issue, CHECKED_OUT and Borrower == tBorrower; after Return,
// AVAILABLE, Borrower empty, rev 3; History is register, issue, return with
// actors tAdmin, tDesk, tBorrower; Render("asset/AV-TRIPOD-01") shows
// "🟢 **AVAILABLE**" and "| Revision | 3 |".
func TestAcceptance01_NormalIssueAndReturn(cur realm, t *testing.T) {
	t.Skip("TODO(Day 3): needs Register, Issue and Return")
}

// 02. A fault reported at return puts the asset on hold (Day 4).
//
// Steps: tDesk Issue(rev 1, tBorrower) -> 2; tBorrower
// ReportFault(rev 2, "damaged") -> 3.
// Expect: HELD at rev 3, Fault == FaultDamaged, Borrower empty; the last
// transition is report-fault CHECKED_OUT -> HELD by tBorrower with code
// "damaged"; an unknown code ("broken") aborts with ErrInvalidFault, unchanged.
func TestAcceptance02_FaultAtReturnHoldsAsset(cur realm, t *testing.T) {
	t.Skip("TODO(Day 4): needs ReportFault")
}

// 03. Issue is refused while HELD, even as a direct transaction (Day 4).
//
// Steps: reach HELD at rev 3 as in 02; tDesk Issue(rev 3, tBorrower).
// Expect: aborts with ErrInvalidTransition; unchanged; checkoutBlocked(HELD).
// The same call through gnokey on gnodev (no UI) fails identically.
func TestAcceptance03_IssueBlockedWhileHeld(cur realm, t *testing.T) {
	t.Skip("TODO(Day 4): needs ReportFault")
}

// 04. Issue is refused while REPAIR_RECORDED (Day 4).
//
// Steps: reach HELD at rev 3; tMaintainer RecordRepair(rev 3, "fixed") -> 4;
// tDesk Issue(rev 4, tBorrower).
// Expect: aborts with ErrInvalidTransition; unchanged; the status page says
// "repair rev 4 waits for an independent inspector".
func TestAcceptance04_IssueBlockedWhileRepairRecorded(cur realm, t *testing.T) {
	t.Skip("TODO(Day 4): needs RecordRepair")
}

// 05. Only the recorded borrower can return the asset (Day 3).
//
// Steps: tDesk Issue(rev 1, tBorrower) -> 2; then Return(rev 2) and
// ReportFault(rev 2, "damaged") from tStranger, from tDesk and from tAdmin.
// Expect: every call aborts with ErrNotBorrower, roles do not help; unchanged
// (CHECKED_OUT, rev 2, Borrower == tBorrower).
func TestAcceptance05_NonBorrowerReturnRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 3): needs Issue and Return")
}

// 06. Only a maintainer can record a repair (Day 4).
//
// Steps: reach HELD at rev 3; RecordRepair(rev 3, "fixed") from tStranger,
// tBorrower, tDesk and tInspector.
// Expect: every call aborts with ErrNotMaintainer; unchanged (HELD, rev 3,
// Repair == nil).
func TestAcceptance06_UnauthorizedRepairRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 4): needs RecordRepair")
}

// 07. Only an inspector can clear a repair (Day 5).
//
// Steps: reach REPAIR_RECORDED at rev 4; ClearRepair(4) from tStranger,
// tBorrower, tDesk and tMaintainer.
// Expect: every call aborts with ErrNotInspector; unchanged (REPAIR_RECORDED,
// rev 4, Repair.Rev == 4).
func TestAcceptance07_UnauthorizedClearanceRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 5): needs ClearRepair")
}

// 08. The maintainer who recorded a repair cannot clear it (Day 5).
//
// Steps: the admin grants tMaintainer the inspector role too; reach HELD at
// rev 3; tMaintainer RecordRepair(rev 3, "fixed") -> 4; tMaintainer
// ClearRepair(4); then tInspector ClearRepair(4).
// Expect: the same-signer call aborts with ErrSameSigner and changes nothing;
// tInspector's call returns 5: AVAILABLE, LastCleared.Maintainer ==
// tMaintainer, LastCleared.Inspector == tInspector, Repair == nil.
func TestAcceptance08_SameSignerClearanceRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 5): needs RecordRepair and ClearRepair")
}

// 09. A stale revision cannot issue (Day 3).
//
// Steps: tDesk Issue(rev 1, tBorrower) -> 2; tBorrower Return(rev 2) -> 3;
// tDesk Issue(rev 1, tStranger), replaying the first issue's revision.
// Expect: aborts with ErrStaleRevision; unchanged (AVAILABLE, rev 3). Also
// Issue(rev 4) (a future revision) aborts with ErrStaleRevision.
func TestAcceptance09_StaleIssueRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 3): needs Issue and Return")
}

// 10. A new fault invalidates the pending clearance (Day 5).
//
// Steps: reach REPAIR_RECORDED at rev 4; tDesk Hold(rev 4, "not-working")
// -> 5; tInspector ClearRepair(4).
// Expect: Hold leaves HELD at rev 5 with Repair == nil; ClearRepair(4) aborts
// with ErrStaleRevision; ClearRepair(5) aborts with ErrInvalidTransition
// (nothing to clear); Issue stays refused until a new RecordRepair (-> 6)
// is cleared by a different inspector (-> 7).
func TestAcceptance10_StaleClearanceAfterNewFault(cur realm, t *testing.T) {
	t.Skip("TODO(Day 5): needs Hold, RecordRepair and ClearRepair")
}

// 11. An asset cannot be issued twice (Day 3).
//
// Steps: tDesk Issue(rev 1, tBorrower) -> 2; tDesk Issue(rev 2, tStranger);
// tDesk Issue(rev 1, tStranger).
// Expect: the second call aborts with ErrInvalidTransition, the replay with
// ErrStaleRevision; both unchanged, Borrower stays tBorrower.
func TestAcceptance11_DoubleIssueRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 3): needs Issue")
}

// 12. History stays bounded (Day 6).
//
// Steps: run MaxHistory + 4 accepted transitions (issue/return cycles).
// Expect: len(History) == MaxHistory; the oldest entries were dropped (the
// first kept Rev is RevisionOf - MaxHistory + 1); revisions are consecutive;
// the status page lists exactly MaxHistory rows, newest first. Register
// refuses asset MaxAssets + 1 with ErrAssetLimit.
func TestAcceptance12_HistoryIsBounded(cur realm, t *testing.T) {
	t.Skip("TODO(Day 6): needs Issue and Return")
}

// Gas measurement (Day 6 and Day 8). Run with:
//
//	gno test -v -print-runtime-metrics -run TestGas ./realm/...
//
// Common inputs: Register, Issue, Return, ReportFault, RecordRepair and
// ClearRepair on testLabel. Record the "--- GAS:" line of each call in the PR,
// then the GAS USED of the same calls with -simulate only on onyx-1
// (README, "Deploy to Onyx").
func TestGas_CommonPath(cur realm, t *testing.T) {
	t.Skip("TODO(Day 6): needs the full lifecycle")
}

// Limit-sized inputs: MaxAssets assets with MaxLabelLen labels, MaxStaff
// staff, every History full; measure one write and Render("") plus
// Render("asset/<label>"). Render runs as a vm/qrender query, capped by the
// node's query gas limit (3,000,000,000 by default).
func TestGas_LimitSizedInputs(cur realm, t *testing.T) {
	t.Skip("TODO(Day 6): needs the full lifecycle")
}

// Hardening (Day 6): every rejected call leaves state exactly as it was.
//
// For each rejection in scenarios 02 to 12, snapshot the asset (Status, Rev,
// Borrower, Fault, Repair, LastCleared, len(History)) and assert equality
// after the abort. In unit tests an abort is caught by revive, which does not
// roll back writes, so this catches any write made before a check.
func TestHardening_RejectedCallsLeaveStateUnchanged(cur realm, t *testing.T) {
	t.Skip("TODO(Day 6): needs the full lifecycle")
}

// Hardening (Day 6): a realm relaying a staff member's call gets no authority.
//
// With testing.NewCodeRealm(proxyRealm) as caller, every lifecycle entry point
// aborts with ErrCallerNotUser, including when the proxy's address was
// granted a role. TestLifecycleFailsClosed already pins this for the stubs.
func TestHardening_RealmCallerRejected(cur realm, t *testing.T) {
	t.Skip("TODO(Day 6): needs the full lifecycle")
}

// Hardening (Day 7): the walletless status page reflects persisted state.
//
// After each step of scenario 08, Render("asset/AV-TRIPOD-01") shows the same
// status, revision, borrower, pending repair and last clearance as StatusOf,
// RevisionOf and the stored Asset; the index row matches too.
func TestHardening_RenderMatchesState(cur realm, t *testing.T) {
	t.Skip("TODO(Day 7): needs the full lifecycle")
}
