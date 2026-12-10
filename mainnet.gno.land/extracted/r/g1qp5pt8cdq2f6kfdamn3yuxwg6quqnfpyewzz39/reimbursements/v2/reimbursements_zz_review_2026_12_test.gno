package reimbursements

// Independent pre-deploy review tests (review_*). They compare the realm's
// restated termsAt/stillPending (DeskInfo, PendingTerms, the desk page)
// against what the primitive actually ENFORCES (Approve -> spendbook/v2
// Spend, ReapDesk -> Reap) at boundary-1, boundary and boundary+1.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// review_ boundary equality, per-window cap. Three desks share one anchor and
// one queued loosening; each is probed at exactly one height so a successful
// Approve on one cannot disturb another.
func TestReview_BoundaryEqualityCapMatchesSpend(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	low := 10 * MinPerPeriod
	high := 50 * MinPerPeriod
	exp := farExpiry()
	anchor := Height()
	d1 := openDeskAs(cur, owner1, approver1, low, MinPeriodBlocks, 0, exp)
	d2 := openDeskAs(cur, owner1, approver1, low, MinPeriodBlocks, 0, exp)
	d3 := openDeskAs(cur, owner1, approver1, low, MinPeriodBlocks, 0, exp)
	for _, d := range []int64{d1, d2, d3} {
		testing.SetRealm(testing.NewUserRealm(owner1))
		uassert.False(t, AmendDesk(cross(cur), d, high, 0, exp))
	}
	r1 := submitAs(cur, claimant1, d1, high, "b-1")
	r2 := submitAs(cur, claimant1, d2, high, "b")
	r3 := submitAs(cur, claimant1, d3, high, "b+1")
	nb := anchor + MinPeriodBlocks

	// boundary - 1
	testing.SkipHeights(nb - 1 - Height())
	uassert.Equal(t, nb-1, Height())
	for _, d := range []int64{d1, d2, d3} {
		_, _, per, _, _, _, _, _, _ := DeskInfo(d)
		uassert.Equal(t, low, per, "b-1 DeskInfo")
		_, _, _, pend := PendingTerms(d)
		uassert.True(t, pend, "b-1 still pending")
		uassert.Equal(t, low, Remaining(d))
		uassert.True(t, strings.Contains(Render("desk/"+itoa(d)), "per-window approval cap: "+itoa(low)+Denom))
	}
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "spendbook: amount exceeds the window cap",
		func() { Approve(cross(cur), r1) })

	// boundary
	testing.SkipHeights(1)
	uassert.Equal(t, nb, Height())
	for _, d := range []int64{d2, d3} {
		_, _, per, _, _, _, _, _, _ := DeskInfo(d)
		uassert.Equal(t, high, per, "b DeskInfo")
		_, _, _, pend := PendingTerms(d)
		uassert.False(t, pend, "b no longer pending")
		uassert.Equal(t, high, Remaining(d))
		page := Render("desk/" + itoa(d))
		uassert.True(t, strings.Contains(page, "per-window approval cap: "+itoa(high)+Denom))
		uassert.False(t, strings.Contains(page, "Until then the terms above are what govern"))
	}
	uassert.Equal(t, high, approveAs(cur, approver1, r2)+high/100) // gross accepted by Spend

	// boundary + 1
	testing.SkipHeights(1)
	_, _, per3, _, _, _, _, _, _ := DeskInfo(d3)
	uassert.Equal(t, high, per3)
	approveAs(cur, approver1, r3)
	// d2 after a write: record now carries the promoted terms, views agree.
	_, _, per2, _, _, _, _, _, _ := DeskInfo(d2)
	uassert.Equal(t, high, per2)

	testing.SetRealm(testing.NewUserRealm(claimant1))
	Retract(cross(cur), r1)
	for _, d := range []int64{d1, d2, d3} {
		closeDeskAs(cur, owner1, d)
	}
	claimAs(cur, claimant1)
	drainFees(cur)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
	assertCountersAgree(t)
}

// review_ boundary equality, expiry. A queued amendment (cap raise + shorter
// expiry) whose expiry is EXACTLY the boundary (e1, the W1C-2 edge) and one
// block after it (e2). DeskInfo's expiry and IsDeskExpired must agree with
// Approve/ReapDesk at b-1, b, b+1.
func TestReview_BoundaryEqualityExpiryMatchesEnforcement(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	anchor := Height()
	nb := anchor + MinPeriodBlocks
	longExp := anchor + 10_000
	e1 := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, longExp)
	e2 := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, longExp)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), e1, 5*MinPerPeriod, 0, nb))
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), e2, 5*MinPerPeriod, 0, nb+1))
	q1 := submitAs(cur, claimant1, e1, MinPerPeriod, "e1")
	q2 := submitAs(cur, claimant1, e2, 5*MinPerPeriod, "e2")

	testing.SkipHeights(nb - 1 - Height())
	for _, d := range []int64{e1, e2} {
		_, _, _, _, _, x, _, _, _ := DeskInfo(d)
		uassert.Equal(t, longExp, x, "b-1: old expiry governs")
		uassert.False(t, IsDeskExpired(d))
		testing.SetRealm(testing.NewUserRealm(mallory))
		uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
			func() { ReapDesk(cross(cur), d) })
	}

	testing.SkipHeights(1) // == nb
	_, _, _, _, _, x1, _, _, _ := DeskInfo(e1)
	uassert.Equal(t, nb, x1)
	uassert.True(t, IsDeskExpired(e1))
	uassert.True(t, strings.Contains(Render("desk/"+itoa(e1)), "This desk has **expired**"))
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has expired",
		func() { Approve(cross(cur), q1) })
	_, _, _, _, _, x2, _, _, _ := DeskInfo(e2)
	uassert.Equal(t, nb+1, x2)
	uassert.False(t, IsDeskExpired(e2))
	approveAs(cur, approver1, q2) // at the raised cap, before the short expiry

	testing.SkipHeights(1) // nb+1
	uassert.True(t, IsDeskExpired(e2))
	_, _, _, _, _, x2b, _, _, _ := DeskInfo(e2)
	uassert.Equal(t, nb+1, x2b)

	// Reaping moves no value and pays the reaper nothing.
	pool := PoolOf(owner1)
	credit := CreditOf(claimant1)
	mal := balanceOf(mallory)
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), e1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), e2)
	uassert.Equal(t, pool, PoolOf(owner1))
	uassert.Equal(t, credit, CreditOf(claimant1))
	uassert.Equal(t, mal, balanceOf(mallory))
	// The stranded request at a reaped desk can be retracted; credit claims.
	testing.SetRealm(testing.NewUserRealm(claimant1))
	Retract(cross(cur), q1)
	uassert.Equal(t, 5*MinPerPeriod-5*MinPerPeriod/100, claimAs(cur, claimant1))

	drainFees(cur)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
	assertCountersAgree(t)
}

// review_ honest-owner renewal reachability. Documented for periodLength
// "reaching past" the expiry; measured here for the two shapes:
//
//	(1) periodLength >= MaxDeskTerm: never renewable.
//	(2) MaxDeskTerm/2 < periodLength < MaxDeskTerm: renewable only inside a
//	    late slot of each window; a renewal made EARLY in window k leaves the
//	    desk un-renewable in window k+1 and it dies on schedule.
func TestReview_LongPeriodRenewalLockout(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)

	// (1)
	a1 := Height()
	big := openDeskAs(cur, owner1, approver1, MinPerPeriod, MaxDeskTerm, 0, a1+MaxDeskTerm)
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "spendbook: no reachable next window boundary",
		func() { AmendDesk(cross(cur), big, MinPerPeriod, 0, Height()+MaxDeskTerm) })
	closeDeskAs(cur, owner1, big)

	// (2) p = 800_000, renewal made early in window 0 (at anchor+10).
	p := int64(800_000)
	a2 := Height()
	d := openDeskAs(cur, owner1, approver1, MinPerPeriod, p, 0, a2+MaxDeskTerm)
	testing.SkipHeights(10)
	newExp := Height() + MaxDeskTerm // = a2+10+864000 < a2+2p = a2+1_600_000
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), d, MinPerPeriod, 0, newExp))
	// into window 1
	testing.SkipHeights(a2 + p + 5 - Height())
	_, _, _, _, _, x, _, _, _ := DeskInfo(d)
	uassert.Equal(t, newExp, x)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "spendbook: no reachable next window boundary",
		func() { AmendDesk(cross(cur), d, MinPerPeriod, 0, Height()+MaxDeskTerm) })
	testing.SkipHeights(newExp - Height())
	uassert.True(t, IsDeskExpired(d))
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), d)

	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// review_ int64 edges of requireDeskExpiry: a hugely negative expiresAt must
// be refused (either by the realm's ceiling via wraparound/overflow panic, or
// by spendbook), never accepted.
func TestReview_ExpiryInt64Edges(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	before := LiveDesks()
	minInt := -rb12MaxInt64 - 1
	for _, e := range []int64{minInt, -1, rb12MaxInt64} {
		testing.SetRealm(testing.NewUserRealm(owner1))
		r := revive(func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, e)
		})
		uassert.True(t, r != nil, "expiresAt "+itoa(e)+" must be refused")
	}
	uassert.Equal(t, before, LiveDesks())
	_ = testutils.TestAddress
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// review_ AmendDesk's documented lower bound. Both the AmendDesk doc and
// requireDeskExpiry's comment say an expiry "at or before the current height
// surfaces as ErrInvalidTerms". That is true for OpenDesk only: spendbook's
// Amend validates against the ANCHOR, so an owner may amend to an expiry in
// (anchor, now] and it is accepted (applied at once, desk dead). Owner-only
// self-harm; no third-party or value effect. Documentation mismatch.
func TestReview_AmendDeskAcceptsExpiryAtOrBeforeNow(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	testing.SkipHeights(50)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.True(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, Height()),
		"accepted, although the doc says an expiry at or before now is refused")
	uassert.True(t, IsDeskExpired(id))
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}
