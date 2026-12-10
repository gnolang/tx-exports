package loans

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W2D-1, W2D-8
// (the loans part), W3C-1 and W3C-2. Each of the audit's own tests was
// written by an independent reviewer as a test that FAILED on v1's bytes;
// here each asserts the fixed behaviour. In v2, W3C-3 was NOT fixed and this
// file pinned the unchanged behaviour so that a later change to it would be
// a deliberate one. v3 is that change: the pin is removed from this file, and
// loans_z_v3_consent_test.gno asserts the opposite. In v3 openAs is an Offer
// immediately Accepted, so every test below runs v2's checks through Offer.
//
// This file sorts after loans_test.gno, whose tests make absolute
// assertions about shared realm state; every ledger credit created here is
// drained before the test ends.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	a12Lender   = testutils.TestAddress("a12lnlender")
	a12Borrower = testutils.TestAddress("a12lnborrower")
	a12Anyone   = testutils.TestAddress("a12lnanyone")
)

func a12Upper(a address) address { return address(strings.ToUpper(string(a))) }

// --- W2D-1: Open's borrower ---

// W2D-1a. The all-uppercase spelling of bob passes IsValid and is a
// different address value from bob. v1 opened the loan, and bob could never
// repay it. v2 refuses it; the lowercase spelling still opens, and bob repays.
func TestAudit202612_W2D1_UppercaseBorrowerRefused(cur realm, t *testing.T) {
	begin()
	up := a12Upper(bob)
	if !up.IsValid() || up == bob {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	before := NumLoans()
	uassert.AbortsWithMessage(t, cur, "borrower must be a valid address, written in lowercase", func() {
		openAs(cur, alice, up, 1_000_000, 0, 1, MinPeriodBlocks)
	})
	uassert.AbortsWithMessage(t, cur, "borrower must be a valid address, written in lowercase", func() {
		openAs(cur, alice, address("g1-not-an-address"), 1_000_000, 0, 1, MinPeriodBlocks)
	})
	uassert.Equal(t, before, NumLoans(), "no loan was recorded")

	// Positive control: the canonical spelling opens, and the named borrower
	// repays the loan opened to him.
	id := openAs(cur, alice, bob, 1_000_000, 0, 1, MinPeriodBlocks)
	uassert.NotAborts(t, cur, func() { repayAs(cur, bob, id, 1_000_000) },
		"the named borrower must be able to repay the loan opened to him")
	_, _, _, _, _, _, _, _, status := LoanInfo(id)
	uassert.Equal(t, LoanRepaid, status)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// W2D-1b. v1's `borrower == lender` check was bypassed by the uppercase
// spelling of the lender's own address. v2 refuses that spelling before the
// check, and the check itself still refuses the canonical one.
func TestAudit202612_W2D1_SelfLoanByUppercaseRefused(cur realm, t *testing.T) {
	begin()
	up := a12Upper(carol)
	if !up.IsValid() || up == carol {
		t.Fatalf("control failed")
	}
	before := NumLoans()
	uassert.AbortsWithMessage(t, cur, "borrower must be a valid address, written in lowercase", func() {
		openAs(cur, carol, up, 1_000_000, 0, 1, MinPeriodBlocks)
	})
	uassert.AbortsWithMessage(t, cur, "lender and borrower must differ", func() {
		openAs(cur, carol, carol, 1_000_000, 0, 1, MinPeriodBlocks)
	})
	uassert.Equal(t, before, NumLoans())
}

// --- W3C-2: this realm as borrower ---

// W3C-2. v1 accepted the realm's own address as borrower: the principal was
// paid realm-to-realm, stayed held outside Liabilities, and the fee recipient
// could sweep it. v2 refuses the loan.
func TestAudit202612_W3C2_SelfBorrowerRefused(cur realm, t *testing.T) {
	begin()
	before := NumLoans()
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the borrower", func() {
		openAs(cur, a12Lender, Address(), 50_000, 0, 1, MinPeriodBlocks)
	})
	uassert.Equal(t, before, NumLoans(), "no loan was recorded")
	uassert.Equal(t, int64(0), LoansOf(a12Lender), "the lender's quota slot was not taken")
}

// --- W2D-8: admin setters taking an address ---

func TestAudit202612_W2D8_AdminSettersRefuseNonCanonicalAndSelf(cur realm, t *testing.T) {
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	up := a12Upper(bob)
	if !up.IsValid() || up == bob {
		t.Fatalf("control failed")
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
		TransferAdmin(cross(cur), up)
	})
	uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
		TransferAdmin(cross(cur), address("g1-not-an-address"))
	})
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin", func() {
		TransferAdmin(cross(cur), Address())
	})
	uassert.Equal(t, savedPending, PendingAdmin(), "nothing was staged")

	uassert.AbortsWithMessage(t, cur, "recipient must be a valid address, written in lowercase", func() {
		SetFeeRecipient(cross(cur), up)
	})
	uassert.AbortsWithMessage(t, cur, "recipient must be a valid address, written in lowercase", func() {
		SetFeeRecipient(cross(cur), address("g1-not-an-address"))
	})
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the fee recipient", func() {
		SetFeeRecipient(cross(cur), Address())
	})
	uassert.Equal(t, savedFR, FeeRecipient(), "the fee recipient did not move")

	// Positive controls: the lowercase spelling is accepted, and the named
	// party can act.
	TransferAdmin(cross(cur), bob)
	SetFeeRecipient(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { AcceptAdmin(cross(cur)) }, "the nominated successor can accept")
	uassert.Equal(t, bob, Admin())
	uassert.Equal(t, int64(0), FeesAccrued(), "precondition: no fees accrued")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	// The fee-recipient gate admits bob; the call then stops at the empty pot.
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() { WithdrawFees(cross(cur)) })
}

// --- W3C-1: the schedule ---

// W3C-1, the audit's own case: MinPrincipal at 0% over MaxInstallments. v1's
// schedule was min(k × 17, 1000): the whole total was due after installment
// 59 and installment 60 was zero. v2's is ceil(1000k/60): after installment
// 59, 984 is due and the final installment is 16.
func TestAudit202612_W3C1_SmallTotalScheduleCrossFoots(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, a12Lender, a12Borrower, MinPrincipal, 0, MaxInstallments, MinPeriodBlocks)
	_, _, _, total, _, inst, period, start, _ := LoanInfo(id)
	uassert.Equal(t, int64(1000), total)
	uassert.Equal(t, int64(17), InstallmentAmount(id), "the largest installment")

	// Through the public view, at the height of installment N−1.
	testing.SkipHeights(start + (inst-1)*period - Height())
	dueBeforeFinal := ScheduledDue(id)
	uassert.Equal(t, int64(984), dueBeforeFinal)
	uassert.True(t, dueBeforeFinal < total, "the final installment is still outstanding after installment N−1")
	uassert.Equal(t, int64(984), AmountDueNow(id))

	// Every installment, read from the realm's schedule: 16 or 17, exactly
	// 40 of them 17, the final one 16, summing to the total.
	l := mustLoan(id)
	sum, highs, last := int64(0), int64(0), int64(0)
	for k := int64(1); k <= inst; k++ {
		got := scheduledDue(l, start+k*period) - scheduledDue(l, start+(k-1)*period)
		if got != 16 && got != 17 {
			t.Fatalf("installment %d is %d, want 16 or 17", k, got)
		}
		if got == 17 {
			highs++
		}
		sum += got
		last = got
	}
	uassert.Equal(t, total, sum)
	uassert.Equal(t, int64(40), highs)
	uassert.Equal(t, int64(16), last)

	// Render states the schedule exactly.
	page := Render("loan/" + itoa(id))
	want := "60 installments of 16 or 17ugnot (40 of 17ugnot, the final one 16ugnot), summing to exactly 1000ugnot"
	uassert.True(t, strings.Contains(page, want), "loan page must state the real schedule:\n"+page)
	uassert.False(t, strings.Contains(page, "~"), "no approximate per-installment figure")

	// Default timing is not part of the schedule and is unchanged from v1:
	// the final due height plus one grace period, refused one block early.
	uassert.Equal(t, start+(inst+1)*period, DefaultableAt(id))
	testing.SkipHeights(DefaultableAt(id) - 1 - Height())
	uassert.False(t, IsDefaultable(id))
	testing.SkipHeights(1)
	uassert.True(t, IsDefaultable(id))
	testing.SetRealm(testing.NewUserRealm(a12Anyone))
	testing.SetOriginCaller(a12Anyone)
	testing.SetOriginSend(nil)
	Default(cross(cur), id)
}

// An evenly divisible loan renders without the "or" clause.
func TestAudit202612_W3C1_RenderExactSchedule(cur realm, t *testing.T) {
	id := openAs(cur, a12Lender, a12Borrower, 1_000_000, 1_000, 4, MinPeriodBlocks) // 1,100,000 / 4
	page := Render("loan/" + itoa(id))
	uassert.True(t, strings.Contains(page, "- 4 installments of 275000ugnot every 10 blocks"), page)
}

// The schedule property over the bounds: for every installment count
// 1..MaxInstallments, a total of every residue class starting at MinPrincipal
// (the smallest totals are the ones v1 got wrong) and the largest totals the
// bounds allow, cumulativeDue is exactly ceil(total×k/N), every installment
// is floor(total/N) or ceil(total/N), the final one is floor(total/N) > 0,
// the N installments sum to the total, and no height asks for more than v1's
// schedule did.
func TestAudit202612_W3C1_ScheduleOverTheBounds(t *testing.T) {
	maxTotal := MaxPrincipal + MaxPrincipal*MaxRateBps/10_000
	pairs := 0
	for n := MinInstallments; n <= MaxInstallments; n++ {
		totals := []int64{maxTotal, maxTotal - 1, MaxPrincipal, MaxPrincipal + 1}
		for d := int64(0); d < n; d++ {
			totals = append(totals, MinPrincipal+d)
		}
		for _, total := range totals {
			pairs++
			lo, hi := total/n, ceilDiv(total, n)
			prev := int64(0)
			for k := int64(1); k <= n; k++ {
				due := cumulativeDue(total, n, k)
				if ref := (total*k + n - 1) / n; due != ref { // total×k <= 1.2e14: no overflow
					t.Fatalf("total %d n %d k %d: cumulativeDue %d, want ceil %d", total, n, k, due, ref)
				}
				inst := due - prev
				if inst != lo && inst != hi {
					t.Fatalf("total %d n %d k %d: installment %d not in {%d,%d}", total, n, k, inst, lo, hi)
				}
				v1 := hi * k
				if v1 > total {
					v1 = total
				}
				if due > v1 {
					t.Fatalf("total %d n %d k %d: v2 due %d exceeds v1 due %d", total, n, k, due, v1)
				}
				prev = due
			}
			if prev != total {
				t.Fatalf("total %d n %d: installments sum to %d", total, n, prev)
			}
			final := total - cumulativeDue(total, n, n-1)
			if final != lo || final <= 0 {
				t.Fatalf("total %d n %d: final installment %d, want floor %d > 0", total, n, final, lo)
			}
		}
	}
	uassert.True(t, pairs > 0, "the sweep ran")
}

// The positivity of the final installment rests on this relation between two
// constants; pin it so lowering MinPrincipal cannot silently undo W3C-1.
func TestAudit202612_W3C1_MinPrincipalExceedsMaxInstallments(t *testing.T) {
	uassert.True(t, MinPrincipal > MaxInstallments,
		"every in-bounds total must be at least the installment count, or floor(total/N) can be 0")
}

// --- W3C-3: fixed in v3 ---
//
// v2's TestAudit202612_W3C3_KnownLimit_UnconsentedLoanStillDefaults pinned
// the unconsented loan. It is removed here because v3 changes that behaviour
// deliberately. The regressions for the fix are in
// loans_z_v3_consent_test.gno.
