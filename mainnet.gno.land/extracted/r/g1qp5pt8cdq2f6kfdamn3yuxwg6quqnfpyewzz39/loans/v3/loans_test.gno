package loans

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("lnadmin")
	alice     = testutils.TestAddress("lnalice") // a lender
	bob       = testutils.TestAddress("lnbob")   // a borrower
	carol     = testutils.TestAddress("lncarol") // a second lender / outsider
)

// Harness facts, carried from the sibling suites: init runs with an empty
// origin context; the banker resets between tests while realm globals persist,
// so conservation is asserted in DELTA form after re-seeding carried
// liabilities; testing.SetRealm arms only the frame that calls it;
// testing.SkipHeights WIPES the origin/realm context.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/loans/v3")
}

// testAccept is the acceptance window the helpers give every offer (v3).
const testAccept = MinAcceptBlocks * 10

// baseline (v3) adds the escrow of open offers to v2's held/users/fees.
type baseline struct{ held, users, fees, escrow int64 }

func begin() baseline {
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return snap()
}
func snap() baseline {
	return baseline{held: Held(), users: ledger.UsersTotal(), fees: FeesAccrued(), escrow: Escrowed()}
}

// conserved asserts ΔHeld == ΔUsers + ΔFees + ΔEscrow + extraSurplus and the
// identity Liabilities == Users + Fees + Escrow (v3: v2 had no escrow).
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dU := ledger.UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	dE := Escrowed() - b.escrow
	if dH != dU+dF+dE+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔU=%d ΔF=%d ΔE=%d ΔS=%d", dH, dU, dF, dE, extraSurplus)
	}
	if Liabilities() != ledger.UsersTotal()+FeesAccrued()+Escrowed() {
		t.Fatalf("Liabilities() = %d, want U+F+E", Liabilities())
	}
}

func coinsOf(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, Denom) }
func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(Denom, n)) }

// offerAs makes an offer: lender attaches the principal (chain-faithful:
// staged AND landed on the realm). Returns the offer id (v3).
func offerAs(cur realm, lender, borrower address, principal, rateBps, installments, period int64) int64 {
	testing.SetRealm(testing.NewUserRealm(lender))
	testing.SetOriginCaller(lender)
	testing.SetOriginSend(ugnot(principal))
	testing.IssueCoins(Address(), ugnot(principal))
	return Offer(cross(cur), borrower, rateBps, installments, period, testAccept)
}

// acceptAs accepts an offer as its borrower, attaching nothing. Returns the
// loan id (v3).
func acceptAs(cur realm, borrower address, offerID int64) int64 {
	testing.SetRealm(testing.NewUserRealm(borrower))
	testing.SetOriginCaller(borrower)
	testing.SetOriginSend(nil)
	return Accept(cross(cur), offerID)
}

// openAs is v2's helper, kept so v2's money tests read the same: in v3 it is
// an Offer by the lender immediately Accepted by the borrower, and it returns
// the LOAN id.
func openAs(cur realm, lender, borrower address, principal, rateBps, installments, period int64) int64 {
	return acceptAs(cur, borrower, offerAs(cur, lender, borrower, principal, rateBps, installments, period))
}

// repayAs pays toward a loan as its borrower.
func repayAs(cur realm, borrower address, loanID, amount int64) {
	testing.SetRealm(testing.NewUserRealm(borrower))
	testing.SetOriginCaller(borrower)
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	Repay(cross(cur), loanID)
}

// --- Offer + Accept: disbursement, the finance charge, validation ---

// v3: Accept disburses the escrowed principal to the borrower and records
// total = principal + floor(principal·rateBps/10000). Once the loan is live
// the money is exactly v2's: nothing of the principal is held.
func TestOpenDisbursesAndChargesInterest(cur realm, t *testing.T) {
	b := begin()
	bobBefore := coinsOf(bob)
	id := openAs(cur, alice, bob, 1_000_000, 1_000, 4, MinPeriodBlocks) // 10% charge
	uassert.Equal(t, bobBefore+1_000_000, coinsOf(bob))                  // principal disbursed

	lender, borrower, principal, total, repaid, inst, _, _, status := LoanInfo(id)
	uassert.Equal(t, alice, lender)
	uassert.Equal(t, bob, borrower)
	uassert.Equal(t, int64(1_000_000), principal)
	uassert.Equal(t, int64(1_100_000), total) // + floor(1,000,000·1000/10000) = +100,000
	uassert.Equal(t, int64(0), repaid)
	uassert.Equal(t, int64(4), inst)
	uassert.Equal(t, LoanActive, status)
	// Installments cross-foot to the total: 1,100,000 / 4 = 275,000 exactly.
	uassert.Equal(t, int64(275_000), InstallmentAmount(id))
	// The realm holds nothing from the principal — it was disbursed.
	b.conserved(t, 0)
	uassert.Equal(t, b.held, Held()) // ΔHeld == 0: principal disbursed, nothing held
}

// v2 (audit 2026-12, W3C-1): the cumulative schedule is ceil(total×k/N), so
// the installments are 333,334 / 333,333 / 333,333 and sum exactly. v1's
// version of this test computed "N−1 installments of per, then the remainder"
// itself instead of reading the realm's schedule, which is how a formula that
// is wrong for small totals passed it; this one reads scheduledDue.
func TestInstallmentsCrossFootWithRemainder(cur realm, t *testing.T) {
	id := openAs(cur, alice, bob, 1_000_000, 0, 3, MinPeriodBlocks) // total 1,000,000 / 3
	_, _, _, total, _, inst, period, start, _ := LoanInfo(id)
	per := InstallmentAmount(id) // ceil(1,000,000/3) = 333,334, the largest installment
	uassert.Equal(t, int64(333_334), per)
	uassert.Equal(t, int64(1_000_000), total)
	l := mustLoan(id)
	want := []int64{333_334, 333_333, 333_333}
	sum := int64(0)
	for k := int64(1); k <= inst; k++ {
		got := scheduledDue(l, start+k*period) - scheduledDue(l, start+(k-1)*period)
		uassert.Equal(t, want[k-1], got)
		uassert.True(t, got > 0 && got <= per)
		sum += got
	}
	uassert.Equal(t, total, sum) // sum is exact
}

func TestOpenValidation(cur realm, t *testing.T) {
	// principal below the floor (coins attached, so it is a payable refusal)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(100))
	testing.IssueCoins(Address(), ugnot(100))
	uassert.AbortsContains(t, cur, "principal must be", func() {
		Offer(cross(cur), bob, 1_000, 4, MinPeriodBlocks, testAccept)
	})
	// lender == borrower
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(Address(), ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "lender and borrower must differ", func() {
		Offer(cross(cur), alice, 1_000, 4, MinPeriodBlocks, testAccept)
	})
	// rate over the cap
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(Address(), ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "rateBps must be", func() {
		Offer(cross(cur), bob, MaxRateBps+1, 4, MinPeriodBlocks, testAccept)
	})
	// too many installments
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(Address(), ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "installments must be", func() {
		Offer(cross(cur), bob, 1_000, MaxInstallments+1, MinPeriodBlocks, testAccept)
	})
	// v3: the acceptance window, both bounds
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(Address(), ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "acceptBlocks must be", func() {
		Offer(cross(cur), bob, 1_000, 4, MinPeriodBlocks, MinAcceptBlocks-1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(Address(), ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "acceptBlocks must be", func() {
		Offer(cross(cur), bob, 1_000, 4, MinPeriodBlocks, MaxAcceptBlocks+1)
	})
	uassert.Equal(t, int64(0), NumOpenOffers(), "no refused offer was recorded")
}

// --- Repay: authorization, the fee split, full repayment, conservation ---

func TestRepayCreditsLenderWithFeeAndClosesLoan(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100) // 1%
	id := openAs(cur, alice, bob, 1_000_000, 1_000, 2, MinPeriodBlocks) // total 1,100,000
	// Only the borrower may repay. Repay is payable (coinio.Receive first), so
	// a wrong party must attach a real payment to reach the borrower check.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(1_000))
	testing.IssueCoins(Address(), ugnot(1_000))
	uassert.AbortsContains(t, cur, "only the borrower may repay", func() {
		Repay(cross(cur), id)
	})
	// Overpayment refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(ugnot(1_100_001))
	testing.IssueCoins(Address(), ugnot(1_100_001))
	uassert.AbortsContains(t, cur, "exceeds the outstanding balance", func() {
		Repay(cross(cur), id)
	})

	// Repay in two parts; the second closes the loan.
	repayAs(cur, bob, id, 600_000)
	_, _, _, _, repaid, _, _, _, status := LoanInfo(id)
	uassert.Equal(t, int64(600_000), repaid)
	uassert.Equal(t, LoanActive, status)
	repayAs(cur, bob, id, 500_000)
	_, _, _, _, repaid2, _, _, _, status2 := LoanInfo(id)
	uassert.Equal(t, int64(1_100_000), repaid2)
	uassert.Equal(t, LoanRepaid, status2)

	// Lender's claimable is the repaid total net of the 1% fee: 1,100,000 - 11,000.
	uassert.Equal(t, int64(1_089_000), ClaimableOf(alice))
	uassert.Equal(t, int64(11_000), FeesAccrued())

	// A repaid loan refuses further repayment.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsContains(t, cur, "loan is repaid", func() {
		Repay(cross(cur), id)
	})

	// Lender claims, fee recipient withdraws. The two coin-attached aborts
	// above (overpayment, closed-loan retry) left their IssueCoins'd coins on
	// the realm as surplus — a harness artifact, since on chain a panic
	// reverts the transfer too — so the fee recipient sweeps it. SweepDenom
	// reserves Liabilities(), so it moves only the true surplus, and after it
	// conservation closes to a zero delta.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	uassert.Equal(t, int64(0), Liabilities())
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom) // recovers the 1,100,002 stuck surplus
	b.conserved(t, 0)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// --- the schedule and default ---

func TestScheduleAndDefault(cur realm, t *testing.T) {
	id := openAs(cur, alice, bob, 1_000_000, 0, 4, MinPeriodBlocks) // total 1,000,000, 4 installments
	// Nothing due at the start.
	uassert.Equal(t, int64(0), ScheduledDue(id))
	uassert.Equal(t, int64(0), AmountDueNow(id))
	uassert.Equal(t, false, IsDefaultable(id))

	// After two periods, two installments are due (2 × 250,000).
	testing.SkipHeights(MinPeriodBlocks * 2)
	uassert.Equal(t, int64(500_000), ScheduledDue(id))
	uassert.Equal(t, int64(500_000), AmountDueNow(id))
	// A borrower who prepays is not "behind".
	repayAs(cur, bob, id, 600_000)
	uassert.Equal(t, int64(0), AmountDueNow(id)) // 500,000 due, 600,000 paid

	// Not defaultable before the grace window (final installment + one period).
	uassert.Equal(t, false, IsDefaultable(id))
	// And Default itself is refused before the grace window, not merely the
	// predicate -- this catches a dropped grace guard.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "not defaultable until height", func() {
		Default(cross(cur), id)
	})
	// Grace is start + (installments+1)·period; skip well past it.
	testing.SkipHeights(MinPeriodBlocks * 6)
	uassert.Equal(t, true, IsDefaultable(id))

	// Default is permissionless; it records the shortfall and freezes the loan.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	Default(cross(cur), id)
	_, _, _, total, repaid, _, _, _, status := LoanInfo(id)
	uassert.Equal(t, LoanDefaulted, status)
	uassert.Equal(t, total-int64(600_000), total-repaid) // shortfall = 400,000
	// A defaulted loan refuses repayment and re-default.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "loan is defaulted", func() { Default(cross(cur), id) })
	// The lender still claims what was repaid.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// A fully-repaid loan is not defaultable.
func TestRepaidLoanNotDefaultable(cur realm, t *testing.T) {
	id := openAs(cur, alice, bob, 1_000_000, 0, 2, MinPeriodBlocks)
	repayAs(cur, bob, id, 1_000_000) // paid in full immediately
	testing.SkipHeights(MinPeriodBlocks * 10)
	uassert.Equal(t, false, IsDefaultable(id))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "loan is repaid", func() { Default(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// --- coins on non-payable paths, quota, admin ---

func TestNonPayablePathsRefuseCoins(cur realm, t *testing.T) {
	id := openAs(cur, alice, bob, 1_000_000, 0, 2, MinPeriodBlocks)
	repayAs(cur, bob, id, 1_000_000)
	// Claim is non-payable.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { ClaimAll(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

func TestPerLenderQuotaBoundary(cur realm, t *testing.T) {
	who := testutils.TestAddress("lnquota")
	for i := int64(0); i < MaxLoansPerLender; i++ {
		openAs(cur, who, bob, 1_000, 0, 1, MinPeriodBlocks)
	}
	uassert.Equal(t, int64(MaxLoansPerLender), LoansOf(who))
	// One more is refused (the >= vs > boundary).
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(ugnot(1_000))
	testing.IssueCoins(Address(), ugnot(1_000))
	uassert.AbortsContains(t, cur, "per-lender loan limit reached", func() {
		Offer(cross(cur), bob, 0, 1, MinPeriodBlocks, testAccept)
	})
}

func TestAdminSurface(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee must be", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	// two-step transfer
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no admin transfer staged", func() { AcceptAdmin(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin())
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, testAdmin, Admin())
}

// --- Render ---

func TestRenderSmoke(cur realm, t *testing.T) {
	id := openAs(cur, alice, bob, 1_000_000, 1_000, 4, MinPeriodBlocks)
	home := Render("")
	if !strings.Contains(home, "loans — unsecured term loans") {
		t.Fatalf("home header missing")
	}
	if !strings.Contains(home, "| "+itoa(id)+" |") {
		t.Fatalf("loan row missing:\n%s", home)
	}
	page := Render("loan/" + itoa(id))
	if !strings.Contains(page, "finance charge 100000"+Denom) {
		t.Fatalf("loan page must show the finance charge:\n%s", page)
	}
	if !strings.Contains(Render("nope"), "unknown path") {
		t.Fatalf("unknown path must say so")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
}

// SweepDenom reserves Liabilities(), so with an unclaimed lender balance AND
// an accrued fee pot present, it moves ONLY out-of-band surplus and leaves the
// ledger whole. This catches a reserve that forgets the liabilities.
func TestSweepReservesLiabilities(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100) // 1% -> a nonzero fee pot
	id := openAs(cur, alice, bob, 1_000_000, 0, 2, MinPeriodBlocks)
	repayAs(cur, bob, id, 1_000_000) // alice claimable 990,000; fee pot 10,000; NEITHER withdrawn
	liabBefore := Liabilities()
	uassert.Equal(t, int64(1_000_000), liabBefore)

	// Out-of-band surplus arrives (a raw transfer, outside any entrypoint).
	testing.IssueCoins(Address(), ugnot(42_000))
	feeRecipBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)

	// Only the 42,000 surplus moved; the lender's claimable and the fee pot
	// are untouched, and Held is back to exactly the liabilities.
	uassert.Equal(t, feeRecipBefore+42_000, coinsOf(testAdmin))
	uassert.Equal(t, int64(990_000), ClaimableOf(alice))
	uassert.Equal(t, int64(10_000), FeesAccrued())
	uassert.Equal(t, liabBefore, Held())

	// Drain to a clean delta.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}
