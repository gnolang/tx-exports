package invoices

// Regression tests for the one finding of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W4B-1, the
// issuer's lifetime face-value total. W4B1a and W4B1b FAIL on v1's bytes
// (the later Issue is refused "issuer lifetime total would overflow"); W4B1c
// is a positive control that passes on both. W4B1d tests v2's two new
// helpers directly and does not compile against v1, which has neither.
//
// This file sorts after invoices_test.gno, so the stateful suite runs first
// and its absolute assertions are undisturbed. Every test uses its own
// issuer and voids and releases every record it creates.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const auditMaxInt64 = int64(9223372036854775807)

var (
	auIssA = testutils.TestAddress("au12w4b1issa")
	auIssB = testutils.TestAddress("au12w4b1issb")
	auIssC = testutils.TestAddress("au12w4b1issc")
	auPay  = testutils.TestAddress("au12w4b1pay")
)

// auBook renders an issuer's book.
func auBook(issuer address) string { return Render(issuer.String()) }

// W4B-1a, the audit row exactly: Issue(MaxInt64), then Void and Release.
// The record is gone but the lifetime total stays at MaxInt64 by design. In
// v1 every later Issue by that address was refused; in v2 the total
// saturates and the issuer keeps working.
func TestAudit202612_W4B1a_HugeIssueThenVoidReleaseDoesNotBlockTheIssuer(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, auIssA, auPay, auditMaxInt64)
	count, invoiced := IssuedOf(auIssA)
	uassert.Equal(t, int64(1), count)
	uassert.Equal(t, auditMaxInt64, invoiced, "control: the first Issue is accepted on v1 and v2 alike")
	voidAs(cur, auIssA, id)
	releaseAs(cur, rando, auIssA, id)
	uassert.Equal(t, 0, RecordsOf(auIssA))

	var id2 int64
	uassert.NotAborts(t, cur, func() { id2 = issueNow(cur, auIssA, auPay, MinInvoiceAmount) },
		"an issuer whose lifetime total reached MaxInt64 must still be able to issue")
	count, invoiced = IssuedOf(auIssA)
	uassert.Equal(t, int64(2), count, "the count still counts")
	uassert.Equal(t, auditMaxInt64, invoiced, "the total saturates; it does not wrap")
	uassert.True(t, strings.Contains(auBook(auIssA), "face value all time: at least "+itoa(auditMaxInt64)+" "+Denom),
		"a saturated total is shown as a lower bound:\n"+auBook(auIssA))
	assertSolvent(t)
	if id2 != 0 {
		tidy(cur, auIssA, id2)
	}
	assertSolvent(t)
}

// W4B-1b, the lifecycle dry run's shape: an issuer with an ordinary running
// total issues MaxInt64 minus that total plus one. v1 refused exactly that
// Issue; v2 accepts it, saturates, and a further Issue also works.
func TestAudit202612_W4B1b_IssuePastTheLimitSaturates(cur realm, t *testing.T) {
	begin()
	a := issueNow(cur, auIssB, auPay, 10_990)
	b := issueNow(cur, auIssB, auPay, 1_300)
	_, running := IssuedOf(auIssB)
	uassert.Equal(t, int64(12_290), running)

	var c, d int64
	uassert.NotAborts(t, cur, func() { c = issueNow(cur, auIssB, auPay, auditMaxInt64-running+1) },
		"an Issue one past the int64 limit must be accepted and saturate the total")
	uassert.NotAborts(t, cur, func() { d = issueNow(cur, auIssB, auPay, MinInvoiceAmount) })
	count, invoiced := IssuedOf(auIssB)
	uassert.Equal(t, int64(4), count)
	uassert.Equal(t, auditMaxInt64, invoiced)
	// The invoice itself carries its own amount, unaffected by saturation.
	if c != 0 {
		_, amt, _, _, _, _ := InvoiceInfo(auIssB, c)
		uassert.Equal(t, auditMaxInt64-running+1, amt)
	}
	assertSolvent(t)
	for _, id := range []int64{a, b, c, d} {
		if id != 0 {
			tidy(cur, auIssB, id)
		}
	}
	assertSolvent(t)
}

// W4B-1c, positive control (passes on v1 and v2): below the limit the total
// is exact and printed bare, with no "at least"; and the per-issuer cap on
// STORED records, the only Issue guard that counts anything, is untouched.
func TestAudit202612_W4B1c_OrdinaryTotalsAreExactAndBare(cur realm, t *testing.T) {
	begin()
	a := issueNow(cur, auIssC, auPay, 2_500)
	b := issueNow(cur, auIssC, auPay, 1_000)
	count, invoiced := IssuedOf(auIssC)
	uassert.Equal(t, int64(2), count)
	uassert.Equal(t, int64(3_500), invoiced)
	page := auBook(auIssC)
	uassert.True(t, strings.Contains(page, "face value all time: 3500 "+Denom), page)
	uassert.False(t, strings.Contains(page, "at least"), page)
	assertSolvent(t)
	tidy(cur, auIssC, a)
	tidy(cur, auIssC, b)
	count, invoiced = IssuedOf(auIssC)
	uassert.Equal(t, int64(2), count, "lifetime figures survive Release, as in v1")
	uassert.Equal(t, int64(3_500), invoiced)
	assertSolvent(t)
}

// W4B-1d. The two helpers, verbatim from r/netting/v2, at and around the
// limit. (v2 only: v1 has neither helper.)
func TestAudit202612_W4B1d_SaturatingAddAndAtLeast(t *testing.T) {
	uassert.Equal(t, int64(7), saturatingAdd(3, 4))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64-1, 1))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64-1, 2))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64, auditMaxInt64))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(12_290, auditMaxInt64-12_289))
	uassert.Equal(t, "5", atLeast(5))
	uassert.Equal(t, itoa(auditMaxInt64-1), atLeast(auditMaxInt64-1))
	uassert.Equal(t, "at least "+itoa(auditMaxInt64), atLeast(auditMaxInt64))
}
