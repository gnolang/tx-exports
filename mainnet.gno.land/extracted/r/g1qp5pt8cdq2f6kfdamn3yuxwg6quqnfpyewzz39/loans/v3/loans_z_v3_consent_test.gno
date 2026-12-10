package loans

// Regression tests for v3's two changes: W3C-3, borrower consent (a loan
// exists only once its borrower has accepted an offer), and the views of
// money owed (0 for a loan that is not active). Each test names the
// behaviour it pins. (a)–(g) are the cases the v3 brief lists.
//
// This file sorts after loans_test.gno and loans_z_audit_2026_12_test.gno.
// Every offer made here is closed and every ledger credit drained before the
// test ends, so NumOpenOffers() and Liabilities() return to where they were.
// A refused payable call is made WITHOUT landing coins on the realm (on
// chain a panic reverts the transfer), so Held() == Liabilities() can be
// asserted absolutely, not only in delta form.

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	v3Lender   = testutils.TestAddress("v3lender")
	v3Lender2  = testutils.TestAddress("v3lender2")
	v3Borrower = testutils.TestAddress("v3borrower")
	v3Borrow2  = testutils.TestAddress("v3borrower2")
	v3Stranger = testutils.TestAddress("v3stranger")
)

// cancelAs calls CancelOffer as `who`, attaching nothing.
func cancelAs(cur realm, who address, offerID int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	CancelOffer(cross(cur), offerID)
}

// offerNoLandAs makes an Offer whose coins are staged but NOT landed: use it
// only for an offer expected to be refused.
func offerNoLandAs(cur realm, lender, borrower address, principal int64) int64 {
	testing.SetRealm(testing.NewUserRealm(lender))
	testing.SetOriginCaller(lender)
	testing.SetOriginSend(ugnot(principal))
	return Offer(cross(cur), borrower, 0, 1, MinPeriodBlocks, testAccept)
}

// v3SumOpen re-derives the escrow from the open offers themselves.
func v3SumOpen() int64 {
	s := int64(0)
	offers.Iterate("", "", func(_ string, v any) bool {
		s += v.(*offer).principal
		return false
	})
	return s
}

// v3Books asserts the custody invariant absolutely: Held == Liabilities ==
// lender claimables + fee pot + escrow, and the escrow equals the principal
// of the offers that are actually open.
func v3Books(t *testing.T, step string) {
	t.Helper()
	if Held() != Liabilities() {
		t.Fatalf("%s: Held %d != Liabilities %d", step, Held(), Liabilities())
	}
	if Liabilities() != ledger.UsersTotal()+FeesAccrued()+Escrowed() {
		t.Fatalf("%s: Liabilities %d != users %d + fees %d + escrow %d",
			step, Liabilities(), ledger.UsersTotal(), FeesAccrued(), Escrowed())
	}
	if Escrowed() != v3SumOpen() {
		t.Fatalf("%s: Escrowed %d != Σ open-offer principal %d", step, Escrowed(), v3SumOpen())
	}
}

// --- (a) no loan record without acceptance ---

// (a) The audit's own W3C-3 case: an offer at the maximum rate to an address
// that never acts. In v2 Open paid the principal to it, recorded a loan, and
// anyone could Default that loan after grace. In v3 no loan record exists,
// nothing reaches the borrower, Default has nothing to act on even far past
// where v2's loan would have been defaultable, the offer can only be
// cancelled, and the lender gets the principal back exactly.
func TestV3_A_NoLoanRecordWithoutAcceptance(cur realm, t *testing.T) {
	begin()
	v3Books(t, "start")
	loansBefore := NumLoans()
	borrowerBefore := coinsOf(v3Borrower)

	oid := offerAs(cur, v3Lender, v3Borrower, MinPrincipal, MaxRateBps, 1, MinPeriodBlocks)
	uassert.Equal(t, loansBefore, NumLoans(), "an offer records no loan")
	uassert.False(t, HasLoan(loansBefore), "no loan record exists")
	uassert.Equal(t, borrowerBefore, coinsOf(v3Borrower), "nothing is paid to an address that has not accepted")
	uassert.True(t, HasOffer(oid))
	uassert.Equal(t, MinPrincipal, Escrowed())
	v3Books(t, "after offer")

	// Far past the point where v2's loan (1 installment) would have been
	// defaultable, and past the offer's expiry.
	testing.SkipHeights(testAccept + 3*MinPeriodBlocks)
	testing.SetRealm(testing.NewUserRealm(v3Stranger))
	testing.SetOriginCaller(v3Stranger)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "unknown loan "+itoa(loansBefore), func() {
		Default(cross(cur), loansBefore)
	})
	uassert.False(t, IsAcceptable(oid))
	// Not even the borrower can turn an expired offer into a loan.
	uassert.AbortsContains(t, cur, "offer expired at height", func() { acceptAs(cur, v3Borrower, oid) })

	// The only exit is a cancel, which anyone may make once it has expired.
	// (In this harness the lender's own balance never paid the principal --
	// the coins are issued to the realm -- so the refund is measured across
	// the cancel.)
	lenderBefore := coinsOf(v3Lender)
	cancelAs(cur, v3Stranger, oid)
	uassert.Equal(t, lenderBefore+MinPrincipal, coinsOf(v3Lender), "the lender is refunded exactly")
	uassert.Equal(t, borrowerBefore, coinsOf(v3Borrower))
	uassert.False(t, HasOffer(oid))
	uassert.Equal(t, loansBefore, NumLoans(), "still no loan")
	uassert.True(t, strings.Contains(Render("loan/"+itoa(loansBefore)), "unknown loan"))
	uassert.Equal(t, int64(0), Escrowed())
	v3Books(t, "after expired cancel")
}

// --- (b) only the named borrower can accept ---

func TestV3_B_OnlyNamedBorrowerAccepts(cur realm, t *testing.T) {
	begin()
	loansBefore := NumLoans()
	oid := offerAs(cur, v3Lender, v3Borrower, 50_000, 0, 2, MinPeriodBlocks)

	uassert.AbortsWithMessage(t, cur, "only the named borrower may accept this offer", func() {
		acceptAs(cur, v3Stranger, oid)
	})
	uassert.AbortsWithMessage(t, cur, "only the named borrower may accept this offer", func() {
		acceptAs(cur, v3Lender, oid)
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/v3intruder"))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the named borrower may accept this offer", func() {
		Accept(cross(cur), oid)
	})
	uassert.True(t, HasOffer(oid), "the offer is still open")
	uassert.Equal(t, loansBefore, NumLoans())
	v3Books(t, "after refused accepts")

	// Positive control: the named borrower accepts, and the principal reaches
	// the borrower in that call, not before.
	before := coinsOf(v3Borrower)
	id := acceptAs(cur, v3Borrower, oid)
	uassert.Equal(t, loansBefore, id, "loan ids are their own sequence")
	uassert.Equal(t, before+50_000, coinsOf(v3Borrower))
	_, borrower, principal, _, _, _, _, _, status := LoanInfo(id)
	uassert.Equal(t, v3Borrower, borrower)
	uassert.Equal(t, int64(50_000), principal)
	uassert.Equal(t, LoanActive, status)
	uassert.False(t, HasOffer(oid), "an accepted offer is closed")
	v3Books(t, "after accept")

	// A realm named as borrower can never accept, because Accept needs a
	// direct call from the borrower's own account. Its offer can only be
	// cancelled, so no loan is created that the borrower could never repay.
	rbPath := "gno.land/r/test/v3realmborrower"
	rb := chain.PackageAddress(rbPath)
	roid := offerAs(cur, v3Lender, rb, 20_000, 0, 1, MinPeriodBlocks)
	testing.SetRealm(testing.NewCodeRealm(rbPath))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "accept with a direct call from the borrower's own account", func() {
		Accept(cross(cur), roid)
	})
	uassert.Equal(t, loansBefore+1, NumLoans())
	lenderBefore := coinsOf(v3Lender)
	cancelAs(cur, v3Lender, roid)
	uassert.Equal(t, lenderBefore+20_000, coinsOf(v3Lender))
	v3Books(t, "after realm-borrower offer cancelled")
}

// --- (c) acceptance after the deadline is refused and the lender refunded ---

func TestV3_C_AcceptAfterDeadlineRefusedLenderRefunded(cur realm, t *testing.T) {
	begin()
	h0 := Height()
	o1 := offerAs(cur, v3Lender, v3Borrower, 30_000, 0, 1, MinPeriodBlocks)
	o2 := offerAs(cur, v3Lender, v3Borrower, 40_000, 0, 1, MinPeriodBlocks)
	_, _, _, _, _, _, offeredAt, expiresAt := OfferInfo(o2)
	uassert.Equal(t, h0, offeredAt)
	uassert.Equal(t, h0+testAccept, expiresAt)

	// The last acceptable height is expiresAt − 1.
	testing.SkipHeights(expiresAt - 1 - Height())
	uassert.True(t, IsAcceptable(o1))
	testing.SetRealm(testing.NewUserRealm(v3Stranger))
	testing.SetOriginCaller(v3Stranger)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the lender or the borrower may cancel before height "+itoa(expiresAt), func() {
		CancelOffer(cross(cur), o2)
	})
	acceptAs(cur, v3Borrower, o1) // accepted on its last acceptable height

	// From expiresAt on, Accept refuses.
	testing.SkipHeights(1)
	uassert.False(t, IsAcceptable(o2))
	uassert.True(t, HasOffer(o2), "an expired offer stays open until someone cancels it")
	uassert.AbortsWithMessage(t, cur, "offer expired at height "+itoa(expiresAt), func() {
		acceptAs(cur, v3Borrower, o2)
	})
	v3Books(t, "at expiry")

	// And anyone may cancel it; the refund goes to the lender, not the caller.
	lenderBefore := coinsOf(v3Lender)
	strangerBefore := coinsOf(v3Stranger)
	cancelAs(cur, v3Stranger, o2)
	uassert.Equal(t, lenderBefore+40_000, coinsOf(v3Lender))
	uassert.Equal(t, strangerBefore, coinsOf(v3Stranger))
	uassert.False(t, HasOffer(o2))
	v3Books(t, "after expired cancel")
}

// --- (d) a cancel before acceptance refunds exactly ---

func TestV3_D_CancelBeforeAcceptanceRefundsExactly(cur realm, t *testing.T) {
	begin()
	escrowBefore, openBefore, loansBefore := Escrowed(), OpenOffersOf(v3Lender), NumLoans()

	// The lender withdraws. (The harness issues the principal to the realm,
	// so the refund is measured across the cancel.)
	o1 := offerAs(cur, v3Lender, v3Borrower, 1_234_567, 500, 3, MinPeriodBlocks)
	uassert.Equal(t, escrowBefore+1_234_567, Escrowed())
	uassert.Equal(t, openBefore+1, OpenOffersOf(v3Lender))
	lenderBefore := coinsOf(v3Lender)
	heldBefore := Held()
	cancelAs(cur, v3Lender, o1)
	uassert.Equal(t, lenderBefore+1_234_567, coinsOf(v3Lender), "exactly the principal came back")
	uassert.Equal(t, heldBefore-1_234_567, Held(), "and exactly that left the realm")
	uassert.Equal(t, escrowBefore, Escrowed())
	uassert.Equal(t, openBefore, OpenOffersOf(v3Lender))
	uassert.False(t, HasOffer(o1))
	uassert.Equal(t, loansBefore, NumLoans())
	uassert.AbortsWithMessage(t, cur, "no open offer "+itoa(o1), func() { acceptAs(cur, v3Borrower, o1) })
	uassert.AbortsWithMessage(t, cur, "no open offer "+itoa(o1), func() { cancelAs(cur, v3Lender, o1) })
	v3Books(t, "after withdraw")

	// The borrower declines: the refund still goes to the LENDER.
	o2 := offerAs(cur, v3Lender, v3Borrower, 77_000, 0, 1, MinPeriodBlocks)
	lenderBefore = coinsOf(v3Lender)
	borrowerBefore := coinsOf(v3Borrower)
	cancelAs(cur, v3Borrower, o2)
	uassert.Equal(t, lenderBefore+77_000, coinsOf(v3Lender))
	uassert.Equal(t, borrowerBefore, coinsOf(v3Borrower))
	uassert.False(t, HasOffer(o2))
	v3Books(t, "after decline")

	// Accept and CancelOffer are not payable.
	o3 := offerAs(cur, v3Lender, v3Borrower, 10_000, 0, 1, MinPeriodBlocks)
	testing.SetRealm(testing.NewUserRealm(v3Borrower))
	testing.SetOriginCaller(v3Borrower)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() { Accept(cross(cur), o3) })
	testing.SetRealm(testing.NewUserRealm(v3Lender))
	testing.SetOriginCaller(v3Lender)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() { CancelOffer(cross(cur), o3) })
	cancelAs(cur, v3Lender, o3)
	v3Books(t, "end")
}

// --- (e) the offer caps ---

// (e1) Per lender: MaxOpenOffersPerLender open offers, and a cancel frees a
// slot.
func TestV3_E1_PerLenderOpenOfferCap(cur realm, t *testing.T) {
	begin()
	who := testutils.TestAddress("v3caplender")
	ids := []int64{}
	for i := 0; i < MaxOpenOffersPerLender; i++ {
		ids = append(ids, offerAs(cur, who, v3Borrower, MinPrincipal, 0, 1, MinPeriodBlocks))
	}
	uassert.Equal(t, int64(MaxOpenOffersPerLender), OpenOffersOf(who))
	uassert.AbortsWithMessage(t, cur, "per-lender open-offer limit reached", func() {
		offerNoLandAs(cur, who, v3Borrower, MinPrincipal)
	})
	cancelAs(cur, who, ids[0])
	uassert.Equal(t, int64(MaxOpenOffersPerLender-1), OpenOffersOf(who))
	ids[0] = offerAs(cur, who, v3Borrower, MinPrincipal, 0, 1, MinPeriodBlocks)
	uassert.Equal(t, int64(MaxOpenOffersPerLender), OpenOffersOf(who))
	for _, id := range ids {
		cancelAs(cur, who, id)
	}
	uassert.Equal(t, int64(0), OpenOffersOf(who))
	v3Books(t, "end")
}

// (e2) Open offers count toward MaxLoansPerLender, so an offer accepted in
// time is never refused on quota.
func TestV3_E2_OpenOffersReserveLoanQuota(cur realm, t *testing.T) {
	begin()
	who := testutils.TestAddress("v3quotalender")
	for i := 0; i < MaxLoansPerLender-5; i++ {
		openAs(cur, who, v3Borrower, MinPrincipal, 0, 1, MinPeriodBlocks)
	}
	ids := []int64{}
	for i := 0; i < 5; i++ {
		ids = append(ids, offerAs(cur, who, v3Borrower, MinPrincipal, 0, 1, MinPeriodBlocks))
	}
	uassert.AbortsWithMessage(t, cur, "per-lender loan limit reached (stored loans plus open offers)", func() {
		offerNoLandAs(cur, who, v3Borrower, MinPrincipal)
	})
	for _, id := range ids {
		uassert.NotAborts(t, cur, func() { acceptAs(cur, v3Borrower, id) }, "a reserved offer always fits the quota")
	}
	uassert.Equal(t, int64(MaxLoansPerLender), LoansOf(who))
	uassert.Equal(t, int64(0), OpenOffersOf(who))
	v3Books(t, "end")
}

// (e3) No realm-wide cap (pre-deploy review S1): offers beyond what a
// shared cap of 500 would have allowed are all accepted, each lender is still
// held to MaxOpenOffersPerLender, and Render stays bounded.
func TestV3_E3_NoGlobalOpenOfferCap(cur realm, t *testing.T) {
	begin()
	uassert.Equal(t, int64(0), NumOpenOffers(), "precondition: no open offers")
	ids := []int64{}
	lenders := 51
	for i := 0; i < lenders; i++ {
		l := testutils.TestAddress("v3gl" + itoa(int64(i)))
		for j := 0; j < MaxOpenOffersPerLender; j++ {
			ids = append(ids, offerAs(cur, l, v3Borrower, MinPrincipal, 0, 1, MinPeriodBlocks))
		}
		uassert.AbortsContains(t, cur, "per-lender open-offer limit reached", func() {
			offerNoLandAs(cur, l, v3Borrower, MinPrincipal)
		})
	}
	total := int64(lenders * MaxOpenOffersPerLender)
	uassert.True(t, total > 500, "more open offers than the removed cap allowed")
	uassert.Equal(t, total, NumOpenOffers())
	uassert.Equal(t, total*MinPrincipal, Escrowed())
	home := Render("")
	uassert.True(t, strings.Contains(home, "("+itoa(RenderLimit)+" most recent of "+itoa(total)+" open)"),
		"the open-offer list is bounded")
	v3Books(t, "many")

	// Clean up: after expiry anyone may cancel; each refund goes to its lender.
	testing.SkipHeights(testAccept)
	for _, id := range ids {
		cancelAs(cur, v3Stranger, id)
	}
	uassert.Equal(t, int64(0), NumOpenOffers())
	uassert.Equal(t, int64(0), Escrowed())
	v3Books(t, "end")
}

// --- (f) views of money owed are 0 on repaid and defaulted loans ---

func TestV3_F_ViewsZeroOnRepaidAndDefaulted(cur realm, t *testing.T) {
	begin()
	// Active loan: the views are v2's (positive control).
	l1 := openAs(cur, v3Lender, v3Borrower, 1_000_000, 0, 4, MinPeriodBlocks)
	testing.SkipHeights(2 * MinPeriodBlocks)
	uassert.Equal(t, int64(500_000), ScheduledDue(l1))
	uassert.Equal(t, int64(500_000), AmountDueNow(l1))
	uassert.Equal(t, int64(1_000_000), Outstanding(l1))
	uassert.Equal(t, int64(0), Shortfall(l1))

	// Repaid: nothing is owed or scheduled, now or later.
	repayAs(cur, v3Borrower, l1, 1_000_000)
	uassert.Equal(t, int64(0), ScheduledDue(l1))
	uassert.Equal(t, int64(0), AmountDueNow(l1))
	uassert.Equal(t, int64(0), Outstanding(l1))
	uassert.Equal(t, int64(0), Shortfall(l1))
	testing.SkipHeights(10 * MinPeriodBlocks)
	uassert.Equal(t, int64(0), ScheduledDue(l1))

	// Defaulted: nothing is payable; the shortfall is a record.
	l2 := openAs(cur, v3Lender, v3Borrower, 1_000_000, 1_000, 2, MinPeriodBlocks) // total 1,100,000
	repayAs(cur, v3Borrower, l2, 300_000)
	testing.SkipHeights(DefaultableAt(l2) - Height())
	testing.SetRealm(testing.NewUserRealm(v3Stranger))
	testing.SetOriginCaller(v3Stranger)
	testing.SetOriginSend(nil)
	Default(cross(cur), l2)
	uassert.Equal(t, int64(0), ScheduledDue(l2))
	uassert.Equal(t, int64(0), AmountDueNow(l2))
	uassert.Equal(t, int64(0), Outstanding(l2))
	uassert.Equal(t, int64(800_000), Shortfall(l2))
	_, _, _, total, repaid, _, _, _, status := LoanInfo(l2)
	uassert.Equal(t, LoanDefaulted, status)
	uassert.Equal(t, int64(800_000), total-repaid, "LoanInfo still carries the raw terms")
	// The views agree with Repay: it refuses this loan.
	testing.SetRealm(testing.NewUserRealm(v3Borrower))
	testing.SetOriginCaller(v3Borrower)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "loan is defaulted", func() { Repay(cross(cur), l2) })
	page := Render("loan/" + itoa(l2))
	uassert.True(t, strings.Contains(page, "outstanding 0ugnot · status defaulted · shortfall recorded at default 800000ugnot"), page)
	uassert.False(t, strings.Contains(page, "behind"), page)

	testing.SetRealm(testing.NewUserRealm(v3Lender))
	testing.SetOriginCaller(v3Lender)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	v3Books(t, "end")
}

// --- (g) Held == Liabilities, escrow included, at every step ---

func TestV3_G_HeldEqualsLiabilitiesAtEveryStep(cur realm, t *testing.T) {
	begin()
	v3Books(t, "start")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100) // 1%, so the fee pot is exercised

	o1 := offerAs(cur, v3Lender, v3Borrower, 1_000_000, 1_000, 2, MinPeriodBlocks) // total 1,100,000
	v3Books(t, "offer o1")
	o2 := offerAs(cur, v3Lender, v3Borrow2, 200_000, 0, 1, MinPeriodBlocks)
	v3Books(t, "offer o2")
	o3 := offerAs(cur, v3Lender2, v3Borrower, 300_000, 0, 1, MinPeriodBlocks)
	v3Books(t, "offer o3")
	uassert.Equal(t, int64(1_500_000), Escrowed())

	l1 := acceptAs(cur, v3Borrower, o1)
	v3Books(t, "accept o1")
	repayAs(cur, v3Borrower, l1, 550_000)
	v3Books(t, "repay part")
	cancelAs(cur, v3Lender, o2)
	v3Books(t, "lender cancels o2")
	testing.SkipHeights(testAccept)
	cancelAs(cur, v3Stranger, o3)
	v3Books(t, "stranger cancels expired o3")
	repayAs(cur, v3Borrower, l1, 550_000)
	v3Books(t, "repay rest")

	// A defaulted loan, with an open offer beside it.
	o4 := offerAs(cur, v3Lender2, v3Borrow2, 100_000, 0, 1, MinPeriodBlocks)
	l4 := acceptAs(cur, v3Borrow2, o4)
	repayAs(cur, v3Borrow2, l4, 40_000)
	v3Books(t, "loan l4 part-repaid")
	o5 := offerAs(cur, v3Lender, v3Borrower, 250_000, 0, 1, MinPeriodBlocks)
	testing.SkipHeights(DefaultableAt(l4) - Height())
	testing.SetRealm(testing.NewUserRealm(v3Stranger))
	testing.SetOriginCaller(v3Stranger)
	testing.SetOriginSend(nil)
	Default(cross(cur), l4)
	v3Books(t, "default l4")

	// Out-of-band coins arrive while o5's principal is escrowed. The sweep
	// takes exactly the surplus; the escrow is part of the reserve.
	testing.IssueCoins(Address(), ugnot(7_000))
	frBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)
	uassert.Equal(t, frBefore+7_000, coinsOf(testAdmin))
	uassert.Equal(t, int64(250_000), Escrowed())
	v3Books(t, "sweep with open escrow")
	// The escrow is still there to pay out: the lender withdraws o5.
	lenderBefore := coinsOf(v3Lender)
	cancelAs(cur, v3Lender, o5)
	uassert.Equal(t, lenderBefore+250_000, coinsOf(v3Lender))
	v3Books(t, "o5 refunded")

	// Drain.
	testing.SetRealm(testing.NewUserRealm(v3Lender))
	testing.SetOriginCaller(v3Lender)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	v3Books(t, "lender claims")
	testing.SetRealm(testing.NewUserRealm(v3Lender2))
	testing.SetOriginCaller(v3Lender2)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	v3Books(t, "lender2 claims")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	v3Books(t, "fees withdrawn")
	uassert.Equal(t, int64(0), Liabilities())
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// --- the schedule starts at acceptance; the fee is fixed at Offer ---

func TestV3_ScheduleStartsAtAcceptanceFeeFixedAtOffer(cur realm, t *testing.T) {
	begin()
	oid := offerAs(cur, v3Lender, v3Borrower, 1_000_000, 0, 4, MinPeriodBlocks) // fee 0 snapshotted
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100) // raised after the offer

	testing.SkipHeights(37)
	h1 := Height()
	id := acceptAs(cur, v3Borrower, oid)
	_, _, _, _, _, inst, period, start, _ := LoanInfo(id)
	uassert.Equal(t, h1, start, "the schedule starts at the acceptance height")
	uassert.Equal(t, h1+(inst+1)*period, DefaultableAt(id))
	uassert.Equal(t, int64(0), ScheduledDue(id))
	testing.SkipHeights(period)
	uassert.Equal(t, int64(250_000), ScheduledDue(id))

	feesBefore := FeesAccrued()
	repayAs(cur, v3Borrower, id, 1_000_000)
	uassert.Equal(t, int64(1_000_000), ClaimableOf(v3Lender), "the fee in force at Offer (0) applies")
	uassert.Equal(t, feesBefore, FeesAccrued())

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(v3Lender))
	testing.SetOriginCaller(v3Lender)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	v3Books(t, "end")
}

// --- the cure window is unchanged (an open operator decision) ---

// After the grace height and before anyone calls Default, the borrower may
// still repay, and repaying in full ends the loan Repaid. v3 does not change
// this; this test pins it so that a change is deliberate.
func TestV3_CureWindowUnchanged(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, v3Lender, v3Borrower, 100_000, 0, 2, MinPeriodBlocks)
	testing.SkipHeights(DefaultableAt(id) + 5 - Height())
	uassert.True(t, IsDefaultable(id))
	repayAs(cur, v3Borrower, id, Outstanding(id))
	_, _, _, _, _, _, _, _, status := LoanInfo(id)
	uassert.Equal(t, LoanRepaid, status, "cure window: unchanged from v2")
	testing.SetRealm(testing.NewUserRealm(v3Stranger))
	testing.SetOriginCaller(v3Stranger)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "loan is repaid", func() { Default(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(v3Lender))
	testing.SetOriginCaller(v3Lender)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	v3Books(t, "end")
}

// --- Render of offers ---

func TestV3_RenderOffers(cur realm, t *testing.T) {
	begin()
	oid := offerAs(cur, v3Lender, v3Borrower, 60_000, 1_000, 3, MinPeriodBlocks)
	home := Render("")
	uassert.True(t, strings.Contains(home, "## Open offers"), home)
	uassert.True(t, strings.Contains(home, "| "+itoa(oid)+" | "+v3Lender.String()+" | "+v3Borrower.String()+" | 60000ugnot | 66000ugnot | 3 |"), home)
	page := Render("offer/" + itoa(oid))
	uassert.True(t, strings.Contains(page, "(no loan exists until this address accepts)"), page)
	uassert.True(t, strings.Contains(page, "3 installments of 22000ugnot every 10 blocks, from the acceptance height"), page)
	uassert.True(t, strings.Contains(page, "acceptable before height"), page)
	testing.SkipHeights(testAccept)
	uassert.True(t, strings.Contains(Render("offer/"+itoa(oid)), "anyone may cancel it, refunding the lender"))
	cancelAs(cur, v3Stranger, oid)
	uassert.True(t, strings.Contains(Render("offer/"+itoa(oid)), "is closed"))
	uassert.True(t, strings.Contains(Render("offer/999999"), "unknown offer"))
	uassert.True(t, strings.Contains(Render("offer/x"), "bad offer id"))
	uassert.True(t, strings.Contains(Render(""), "(none)"))
	v3Books(t, "end")
}
