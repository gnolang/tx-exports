package reimbursements

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W4D-1, W1C-1,
// W4D-2, the spendbook/v2 switch that W1C-1 depends on, and the
// approver-is-this-realm refusal. The W1C-1 and W4D-1/W4D-2 tests are ports
// of the independent reviewers' own tests, which FAILED on v1's bytes; here
// each asserts the fixed behaviour.
//
// This file sorts after reimbursements_test.gno, whose tests make
// assertions about shared realm state. Every desk, pool, credit and fee
// created here is removed before its test ends, every lifetime counter a
// test stages is restored, and solvency is re-asserted. One test advances
// the height by MaxDeskTerm blocks; every test here measures heights
// relative to Height().

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const rb12MaxInt64 = int64(9223372036854775807)

func rb12Line(s, needle string) string {
	for _, l := range strings.Split(s, "\n") {
		if strings.Contains(l, needle) {
			return l
		}
	}
	return ""
}

// rb12DropDesksAfter removes every desk with an id above `after` through the
// same two calls CloseDesk makes (spendbook Revoke, then dropDesk), without
// staging thousands of owner frames. Revoke does not check expiry, so it
// also removes expired desks. Cleanup only.
func rb12DropDesksAfter(t *testing.T, after int64) {
	for id := after + 1; id <= nextDeskID; id++ {
		v := desks.Get(padID(id))
		if v == nil {
			continue
		}
		d := v.(*desk)
		if err := book.Revoke(d.allowID, d.owner.String()); err != nil {
			t.Fatalf("cleanup revoke desk %d: %s", id, err.Error())
		}
		dropDesk(d)
	}
}

// --- W1C-1: the page and DeskInfo state the terms that govern ---

// W1C-1 (ported from audit_w1_desk_page_test.gno). After the boundary at
// which a queued loosening takes effect, v1's page and DeskInfo still named
// the superseded per-window cap, and the page said "Until then the terms
// above are what govern". The test first proves the loosened cap governs
// ENFORCEMENT (a real approval above the old cap), then reads the page and
// DeskInfo for a second desk in the same state before anything has written
// its record. v2 adds the control the port lacked: before the boundary the
// page, DeskInfo and PendingTerms must still show the old cap as governing
// and the new one as queued.
func TestAudit202612_W1C1_DeskPageAndDeskInfoStateGoverningTerms(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	low := 10 * MinPerPeriod  // 10_000
	high := 50 * MinPerPeriod // 50_000
	exp := farExpiry()
	id := openDeskAs(cur, owner1, approver1, low, MinPeriodBlocks, 0, exp)

	// Loosening: queued for the next boundary.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, high, 0, exp))

	// Cross the boundary with no write in between.
	testing.SkipHeights(MinPeriodBlocks)

	// Enforcement already uses the queued cap.
	uassert.Equal(t, high, Remaining(id))
	req := submitAs(cur, claimant1, id, high, "audit w1: approval at the loosened cap")
	testing.SkipHeights(1)
	approveAs(cur, approver1, req) // succeeds: 50_000 > the stored cap 10_000

	// A second desk in the same state, observed before any write.
	exp2 := farExpiry()
	id2 := openDeskAs(cur, owner1, approver1, low, MinPeriodBlocks, 0, exp2)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id2, high, 0, exp2))

	// Control, BEFORE the boundary: the old cap governs and the new one is
	// reported as queued, by every view.
	uassert.Equal(t, low, Remaining(id2))
	before := Render("desk/" + itoa(id2))
	uassert.True(t, strings.Contains(before, "per-window approval cap: "+itoa(low)+Denom),
		"before the boundary the page must name the cap in force: "+rb12Line(before, "per-window approval cap"))
	uassert.True(t, strings.Contains(before, "Until then the terms above are what govern"),
		"before the boundary the queued-amendment note must be shown")
	_, _, perBefore, _, _, _, _, _, _ := DeskInfo(id2)
	uassert.Equal(t, low, perBefore)
	qPer, _, _, queued := PendingTerms(id2)
	uassert.True(t, queued)
	uassert.Equal(t, high, qPer)

	// AFTER the boundary.
	testing.SkipHeights(MinPeriodBlocks)
	uassert.Equal(t, high, Remaining(id2))

	page := Render("desk/" + itoa(id2))
	if !strings.Contains(page, "per-window approval cap: "+itoa(high)+Denom) {
		t.Errorf("desk page names a per-window cap that does not govern: Remaining=%d but page says %q",
			Remaining(id2), rb12Line(page, "per-window approval cap"))
	}
	if strings.Contains(page, "Until then the terms above are what govern") {
		t.Errorf("desk page asserts the superseded terms govern, past the boundary at which the queued terms took effect")
	}
	_, _, recPer, _, _, _, _, _, _ := DeskInfo(id2)
	if recPer != high {
		t.Errorf("DeskInfo perPeriod=%d while %d governs", recPer, high)
	}
	_, _, _, stillQueued := PendingTerms(id2)
	uassert.False(t, stillQueued, "an amendment in force is not pending")

	closeDeskAs(cur, owner1, id)
	closeDeskAs(cur, owner1, id2)
	claimAs(cur, claimant1)
	drainFees(cur)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// W1C-1, the expiry half, and the reason v2 imports spendbook/v2. A single
// amendment that raises perPeriod and SHORTENS the expiry is queued as a
// whole. From the boundary the shorter expiry governs: DeskInfo and the page
// report it, and Approve and ReapDesk enforce it. Under spendbook v1 (and so
// in reimbursements v1) the page could not have been made to agree with
// enforcement: Approve and ReapDesk read the OLD, later expiry, so an
// approver could approve at the raised cap past the shorter one (the
// catalog's "fail-closed half refuted" amendment to v1's Y1 limitation, and
// budgets' W5A-1).
func TestAudit202612_W1C1_GoverningExpiryIsTheEnforcedExpiry(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	start := Height()
	longExp := start + 10_000
	shortExp := start + MinPeriodBlocks + 50 // after the first boundary
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, longExp)

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, 5*MinPerPeriod, 0, shortExp),
		"a cap raise with a shorter expiry is queued as a whole")
	_, _, per0, _, _, exp0, _, _, _ := DeskInfo(id)
	uassert.Equal(t, MinPerPeriod, per0)
	uassert.Equal(t, longExp, exp0)

	// Past the boundary, before the short expiry: the new terms govern.
	testing.SkipHeights(MinPeriodBlocks + 10)
	_, _, per1, _, _, exp1, _, _, _ := DeskInfo(id)
	uassert.Equal(t, 5*MinPerPeriod, per1)
	uassert.Equal(t, shortExp, exp1)
	uassert.Equal(t, 5*MinPerPeriod, Remaining(id))
	uassert.False(t, IsDeskExpired(id))
	req := submitAs(cur, claimant1, id, 5*MinPerPeriod, "filed before the short expiry")

	// At the short expiry: expired by every reading, and enforced.
	testing.SkipHeights(shortExp - Height())
	uassert.True(t, IsDeskExpired(id), "the governing expiry has passed")
	uassert.Equal(t, int64(0), Remaining(id))
	_, _, _, _, _, exp2, _, _, _ := DeskInfo(id)
	uassert.Equal(t, shortExp, exp2)
	page := Render("desk/" + itoa(id))
	uassert.True(t, strings.Contains(page, "- expiry: block "+itoa(shortExp)), rb12Line(page, "expiry"))
	uassert.True(t, strings.Contains(page, "This desk has **expired**"))

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has expired",
		func() { Approve(cross(cur), req) })
	uassert.Equal(t, 100*MinFunding, PoolOf(owner1), "nothing was approved past the owner's expiry")

	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), id)

	retractAs(cur, claimant1, req)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
	assertCountersAgree(t)
}

// --- W4D-1: every desk expires ---

// W4D-1a. 0 ("no expiry") and an expiry more than MaxDeskTerm blocks ahead
// are refused by OpenDesk and by AmendDesk; exactly MaxDeskTerm is accepted,
// and restating a desk's current expiry always is.
func TestAudit202612_W4D1_DeskExpiryIsRequiredAndBounded(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	const msg = "expiresAt must be set, at most 864000 blocks after the current height: every desk expires"
	uassert.Equal(t, int64(864_000), MaxDeskTerm)
	before := LiveDesks()

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, 0)
	})
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		OpenDesk(cross(cur), approver1, "", MinPerPeriod, 0, 0, 0)
	})
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0,
			Height()+MaxDeskTerm+1)
	})
	// An expiry at or before now is spendbook's refusal, not this realm's.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "spendbook: invalid terms", func() {
		OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, Height())
	})
	uassert.Equal(t, before, LiveDesks(), "no desk was recorded")

	// Exactly MaxDeskTerm ahead is accepted.
	exp := Height() + MaxDeskTerm
	id := openDeskAs(cur, owner1, approver1, 2*MinPerPeriod, MinPeriodBlocks, 0, exp)
	_, _, _, _, _, got, _, _, _ := DeskInfo(id)
	uassert.Equal(t, exp, got)

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		AmendDesk(cross(cur), id, 2*MinPerPeriod, 0, 0)
	})
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		AmendDesk(cross(cur), id, 2*MinPerPeriod, 0, Height()+MaxDeskTerm+1)
	})

	// Later, restating the same expiry still passes (it was at most
	// MaxDeskTerm ahead when set, so it is less now), and a tightening of
	// the cap with it applies at once.
	testing.SkipHeights(1_000)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.True(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, exp))

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// W4D-1b (ported from audit_w4_test.gno). MaxLiveDesks/MaxDesksPerOwner
// addresses each fund MinFunding, open MaxDesksPerOwner desks with the
// furthest expiry allowed, and withdraw the pool again, so the fill holds no
// capital. At that moment the table IS full and an honest owner's OpenDesk
// is refused; that is the stated residual, asserted rather than hidden. What
// v2 changes is that the fill is not permanent: once MaxDeskTerm blocks pass
// with no renewal, anyone may reap a squatting desk, and the honest owner
// then opens one. In v1 the same desks had expiresAt = 0, ReapDesk could
// never clear them, and the honest OpenDesk stayed refused for good.
func TestAudit202612_W4D1_DeskTableSybilFillDrains(cur realm, t *testing.T) {
	b := begin()
	funded0, returned0, next0 := lifetimeFunded, lifetimeReturned, nextDeskID

	sybils := MaxLiveDesks / int(MaxDesksPerOwner)
	uassert.Equal(t, 0, int(LiveDesks()), "the suite leaves no live desk behind")

	// The audit's exact attack first: a desk that never expires. Refused.
	// (On v1's bytes it opens; it is dropped again so the fill below still
	// measures the same table.)
	probe := testutils.TestAddress("rb12syb-probe")
	fundAs(cur, probe, MinFunding)
	testing.SetRealm(testing.NewUserRealm(probe))
	uassert.AbortsWithMessage(t, cur,
		"expiresAt must be set, at most 864000 blocks after the current height: every desk expires",
		func() { OpenDesk(cross(cur), approver1, "", MinPerPeriod, 0, 0, 0) })
	rb12DropDesksAfter(t, next0)
	withdrawAllAs(cur, probe)

	firstID := int64(0)
	for i := 0; i < sybils; i++ {
		a := testutils.TestAddress("rb12syb" + strconv.Itoa(i))
		fundAs(cur, a, MinFunding)
		for j := int64(0); j < MaxDesksPerOwner; j++ {
			id := openDeskAs(cur, a, approver1, MinPerPeriod, 0, 0, farExpiry())
			if firstID == 0 {
				firstID = id
			}
		}
		withdrawAllAs(cur, a) // the 1 GNOT goes straight back out
	}
	uassert.Equal(t, b.pooled, TotalPooled(), "the fill holds no capital")
	uassert.Equal(t, int64(MaxLiveDesks), LiveDesks())

	// The residual: right now an honest, funded owner is refused.
	honest := testutils.TestAddress("rb12honest")
	fundAs(cur, honest, 10*MinFunding)
	testing.SetRealm(testing.NewUserRealm(honest))
	uassert.AbortsWithMessage(t, cur, "spendbook: live allowance cap reached", func() {
		OpenDesk(cross(cur), approver2, "", MinPerPeriod, 0, 0, Height()+MaxDeskTerm)
	})
	// And nobody can reap a squatting desk before its expiry.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired", func() {
		ReapDesk(cross(cur), firstID)
	})

	// MaxDeskTerm blocks later, with no renewal, the fill has drained: a
	// stranger reaps a squatting desk, and the honest owner opens one.
	testing.SkipHeights(MaxDeskTerm)
	uassert.True(t, IsDeskExpired(firstID))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.NotAborts(t, cur, func() {
		ReapDesk(cross(cur), firstID)
	}, "W4D-1: a squatting desk must become clearable by someone other than its owner")
	uassert.Equal(t, int64(MaxLiveDesks-1), LiveDesks())
	testing.SetRealm(testing.NewUserRealm(honest))
	uassert.NotAborts(t, cur, func() {
		OpenDesk(cross(cur), approver2, "", MinPerPeriod, 0, 0, Height()+MaxDeskTerm)
	}, "W4D-1: an honest funded owner must be able to open a desk once the squat lapses")

	// --- restore ---
	rb12DropDesksAfter(t, next0)
	uassert.Equal(t, 0, int(LiveDesks()))
	withdrawAllAs(cur, honest)
	lifetimeFunded, lifetimeReturned = funded0, returned0
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// W4D-1c. The honest owner's side of the fix: a desk is kept alive by
// extending its expiry with AmendDesk at least one window before it passes.
// Under spendbook/v2 the queued extension governs from the boundary with no
// further call, so the desk survives its old expiry, cannot be reaped there,
// and keeps settling. (On v1's bytes the extension was lost at the old expiry
// and the desk was reapable there: AUDIT.md Y1.) A lifetime-window desk has
// no boundary, so its expiry cannot be extended; it ends on schedule.
func TestAudit202612_W4D1_OwnerRenewalKeepsDeskAlive(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	oldExp := Height() + MaxDeskTerm
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, oldExp)

	// Near the end of the term, renew to the furthest allowed expiry.
	testing.SkipHeights(MaxDeskTerm - 2*MinPeriodBlocks)
	newExp := Height() + MaxDeskTerm
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, newExp),
		"an extension is a loosening and is queued")

	// Past the old expiry with no further call.
	testing.SkipHeights(2*MinPeriodBlocks + 1)
	uassert.True(t, Height() > oldExp)
	uassert.False(t, IsDeskExpired(id))
	_, _, _, _, _, got, _, _, _ := DeskInfo(id)
	uassert.Equal(t, newExp, got)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), id) })
	req := submitAs(cur, claimant1, id, MinPerPeriod, "after the renewal")
	approveAs(cur, approver1, req)
	claimAs(cur, claimant1)

	// A lifetime-window desk cannot be extended.
	lifeExp := Height() + 1_000
	life := openDeskAs(cur, owner1, approver1, MinPerPeriod, 0, 0, lifeExp)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "spendbook: no reachable next window boundary",
		func() { AmendDesk(cross(cur), life, MinPerPeriod, 0, lifeExp+1_000) })
	testing.SkipHeights(1_000)
	uassert.True(t, IsDeskExpired(life))
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), life)

	closeDeskAs(cur, owner1, id)
	drainFees(cur)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// --- W4D-2: lifetime counters saturate and gate nothing ---

// W4D-2 (ported from audit_w4_test.gno, extended). lifetimeFunded grows by
// the full amount on every Fund/WithdrawPoolAll cycle at no cost. In v1 it
// was a checked add and Fund refused realm-wide once it would overflow. In v2
// it saturates, and so does every other lifetime counter: once Fund no longer
// stops at the limit, recycled value can carry lifetimeReturned,
// lifetimeApproved and lifetimeClaimed there too, and in v1 those gated
// WithdrawPool, Approve and Claim. Each counter is staged one step short of
// the limit and the entrypoint that grows it is driven.
func TestAudit202612_W4D2_LifetimeCountersSaturate(cur realm, t *testing.T) {
	b := begin()
	funded0, returned0 := lifetimeFunded, lifetimeReturned
	approved0, approvals0 := lifetimeApproved, lifetimeApprovals
	claimed0, submitted0 := lifetimeClaimed, lifetimeSubmitted
	rejected0, retracted0, expired0 := lifetimeRejected, lifetimeRetracted, lifetimeExpired

	// The recycling half, with real calls: no capital stays at rest.
	cycler := testutils.TestAddress("rb12cycler")
	const lap = int64(50) * MinFunding
	for i := 0; i < 4; i++ {
		fundAs(cur, cycler, lap)
		withdrawAllAs(cur, cycler)
	}
	uassert.Equal(t, funded0+4*lap, lifetimeFunded)
	uassert.Equal(t, b.pooled, TotalPooled())

	// Fund at the limit.
	lifetimeFunded = rb12MaxInt64 - MinFunding + 1
	victim := testutils.TestAddress("rb12victim")
	testing.SetRealm(testing.NewUserRealm(victim))
	testing.SetOriginSend(ugnot(10 * MinFunding))
	testing.IssueCoins(Address(), ugnot(10*MinFunding))
	uassert.NotAborts(t, cur, func() {
		Fund(cross(cur))
	}, "W4D-2: a stranger's Fund must not depend on a display counter")
	testing.SetOriginSend(nil)
	uassert.Equal(t, rb12MaxInt64, lifetimeFunded)
	uassert.Equal(t, 10*MinFunding, PoolOf(victim))

	// WithdrawPool at the limit.
	lifetimeReturned = rb12MaxInt64 - 1
	testing.SetRealm(testing.NewUserRealm(victim))
	uassert.NotAborts(t, cur, func() { WithdrawPool(cross(cur), MinFunding) })
	uassert.Equal(t, rb12MaxInt64, lifetimeReturned)

	// Submit, Approve and Claim at the limit.
	id := openDeskAs(cur, victim, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	lifetimeSubmitted = rb12MaxInt64
	req := submitAs(cur, claimant1, id, MinFunding, "at the counter limit")
	uassert.Equal(t, rb12MaxInt64, lifetimeSubmitted)
	lifetimeApproved = rb12MaxInt64 - 1
	lifetimeApprovals = rb12MaxInt64
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.NotAborts(t, cur, func() { Approve(cross(cur), req) })
	uassert.Equal(t, rb12MaxInt64, lifetimeApproved)
	uassert.Equal(t, rb12MaxInt64, lifetimeApprovals)
	lifetimeClaimed = rb12MaxInt64 - 1
	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.NotAborts(t, cur, func() { Claim(cross(cur)) })
	uassert.Equal(t, rb12MaxInt64, lifetimeClaimed)

	// Reject, Retract and ExpireRequest at the limit.
	lifetimeRejected, lifetimeRetracted, lifetimeExpired = rb12MaxInt64, rb12MaxInt64, rb12MaxInt64
	r1 := submitAs(cur, claimant1, id, MinFunding, "to reject")
	r2 := submitAs(cur, claimant1, id, MinFunding, "to retract")
	r3 := submitAs(cur, claimant1, id, MinFunding, "to expire")
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.NotAborts(t, cur, func() { Reject(cross(cur), r1, "no") })
	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.NotAborts(t, cur, func() { Retract(cross(cur), r2) })
	testing.SkipHeights(RequestTTL)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.NotAborts(t, cur, func() { ExpireRequest(cross(cur), r3) })
	uassert.Equal(t, rb12MaxInt64, lifetimeRejected)
	uassert.Equal(t, rb12MaxInt64, lifetimeRetracted)
	uassert.Equal(t, rb12MaxInt64, lifetimeExpired)

	// A saturated figure is printed as a lower bound, never as exact.
	index := Render("")
	uassert.True(t, strings.Contains(index, "at least "+itoa(rb12MaxInt64)),
		rb12Line(index, "lifetime funded"))

	// --- restore ---
	closeDeskAs(cur, victim, id)
	drainFees(cur)
	withdrawAllAs(cur, victim)
	lifetimeFunded, lifetimeReturned = funded0, returned0
	lifetimeApproved, lifetimeApprovals = approved0, approvals0
	lifetimeClaimed, lifetimeSubmitted = claimed0, submitted0
	lifetimeRejected, lifetimeRetracted, lifetimeExpired = rejected0, retracted0, expired0
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
	assertCountersAgree(t)
}

// --- canonical addresses ---

// OpenDesk's approver is the only address argument this realm stores (the
// fee collector is a compile-time constant; every other party is the
// caller). v1 already refused an invalid or non-lowercase approver. v2 also
// refuses this realm's own address, which can never call Approve, so a desk
// appointing it could only strand the requests filed at it.
func TestAudit202612_ApproverMustBeCanonicalAndNotThisRealm(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	before := LiveDesks()

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be a desk's approver", func() {
		OpenDesk(cross(cur), Address(), "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	})
	upper := address(strings.ToUpper(string(approver1)))
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur,
		"approver is not a valid address in canonical (lowercase) form", func() {
			OpenDesk(cross(cur), upper, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})
	upperSelf := address(strings.ToUpper(string(Address())))
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur,
		"approver is not a valid address in canonical (lowercase) form", func() {
			OpenDesk(cross(cur), upperSelf, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})
	uassert.Equal(t, before, LiveDesks(), "no desk was recorded")

	// Positive control: a canonical third-party approver opens.
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}
