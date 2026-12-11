package invoices

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/coinio"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	iss1  = testutils.TestAddress("inviss1")
	iss2  = testutils.TestAddress("inviss2")
	pay1  = testutils.TestAddress("invpay1")
	pay2  = testutils.TestAddress("invpay2")
	rando = testutils.TestAddress("invrando")

	// scratch is used only by the two bound/ordering tests, which create
	// dozens of records. They clean up after themselves completely, so no
	// other test sees their state — but they get their own issuer anyway,
	// because a cleanup bug there would otherwise corrupt every test that
	// runs later and the failure would point at the wrong realm.
	scratch = testutils.TestAddress("invscratch")
)

// HARNESS NOTES. Carried from the payroll, budgets and crowdfund suites —
// measured there, relied on here:
//
//   - testing.SetRealm records the override per FRAME INDEX: stage the
//     caller INLINE in this test function's own frame before a uassert
//     call, or inside a helper that stages and calls in one frame of its
//     own. Never inside a uassert closure — that staging does not take.
//
//   - testing.SkipHeights REPLACES the whole context (OriginCaller,
//     CurrentRealm, OriginSend included). Re-stage after every skip. The
//     overdue tests below skip, so that is where this bites.
//
//   - Realm globals PERSIST across tests while banker state resets per
//     test. begin() disarms any leftover envelope and re-seeds the realm's
//     bank to its carried liabilities, so solvency is asserted in DELTA
//     form and every test tidies up after itself.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain the whole transaction reverts. Every abort asserted
//     below happens strictly BEFORE this realm writes state, with two
//     exceptions that assert the untouched state directly rather than
//     relying on a rollback that does not happen:
//     TestPayRefusalCreditsNothing and TestVoidDoesNotReversePayments.
//
//   - The SEND envelope is process-global: a staged envelope must be
//     cleared (SetOriginSend(nil)) before the next non-payable call, or
//     rejectStraySend fires and the test asserts the harness leak instead
//     of the guard.
//
//   - Aborts* vs Panics* is chosen by the CALL SHAPE, not by the code
//     under test. A crossing entrypoint invoked as F(cross(cur), ...)
//     crosses a realm boundary, so its panic is an ABORT. A plain
//     accessor like Outstanding(issuer, id) has no realm parameter and is
//     a local call from this same package, so its panic never crosses and
//     Aborts* cannot see it at all. Those use PanicsWithMessage.
//
// unsafe.CurrentRealm() is not available to a unit test, so `self` is
// seeded from the package path the same way the chain derives it.
func init() {
	self = chain.PackageAddress(
		"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/invoices/v2")
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

type baseline struct {
	held    int64
	settled int64
	fees    int64
	records int
}

func begin() baseline {
	testing.SetOriginSend(nil)
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{
		held:    Held(),
		settled: SettledTotal(),
		fees:    FeesAccrued(),
		records: Records(),
	}
}

// assertSolvent asserts the halves of Held == Liabilities + Surplus that
// can actually FAIL. The identity itself is definitional, because Surplus()
// is DEFINED as Held() - Liabilities(); asserting it would be a tautology
// dressed as a check. What can fail is that the realm owes more than it
// holds, and that Liabilities decomposes exactly into issuer balances plus
// the fee pot.
//
// THE ABSENCE OF A POOL TERM IS THE POINT, and it is asserted rather than
// merely documented: payroll's invariant is Held == Pooled + Liabilities +
// Surplus, and this realm has no Pooled because an invoice is unfunded at
// creation. A future edit that added a prefunded reserve would have to
// break this line to do it.
//
// It also re-derives both per-issuer counters the slow way, from the
// invoice tree. They are maintained incrementally on four different paths
// (Issue, Pay, Void, Release), which is exactly the shape that drifts
// silently — and `records` in particular is a CAP, so a counter that
// over-counts locks an issuer out and one that under-counts defeats the
// gas bound the issuer-scoped getters depend on.
func assertSolvent(t *testing.T) {
	uassert.True(t, Held() >= Liabilities())
	uassert.Equal(t, SettledTotal()+FeesAccrued(), Liabilities())

	stored := map[string]int{}
	open := map[string]int{}
	n := 0
	invoices.Iterate("", "", func(k string, v any) bool {
		inv := v.(*invoice)
		// The key must agree with the record it stores, or an
		// issuer-prefixed iteration would walk someone else's book.
		uassert.Equal(t, k, invKey(inv.issuer, inv.id))
		uassert.True(t, inv.paid >= 0)
		uassert.True(t, inv.paid <= inv.amount)
		uassert.True(t, inv.id > 0 && inv.id < NextID())
		if inv.status == StatusOpen {
			// An open invoice always still owes something: Pay flips the
			// status the moment the balance reaches zero, so a
			// fully-paid-yet-open record would be an unreachable state.
			uassert.True(t, inv.paid < inv.amount)
			open[inv.issuer.String()]++
		}
		stored[inv.issuer.String()]++
		n++
		return false
	})
	uassert.Equal(t, n, Records())

	seen := 0
	issuers.Iterate("", "", func(k string, v any) bool {
		r := v.(*issuerRec)
		uassert.Equal(t, stored[k], r.records)
		uassert.Equal(t, open[k], r.open)
		uassert.True(t, r.records <= MaxRecordsPerIssuer)
		uassert.True(t, r.open <= r.records)
		uassert.True(t, r.issued >= int64(r.records))
		seen++
		return false
	})
	uassert.Equal(t, seen, Issuers())

	// Every issuer named in the invoice tree must have a record. The
	// iteration above walks the issuers tree, so an invoice whose issuer
	// has no record at all would be invisible to it.
	for k := range stored {
		uassert.NotNil(t, getIssuer(k))
	}
}

// --- call helpers: one frame each, staging and calling together ---

func issueAs(cur realm, from, payer address, amount, dueHeight int64, memo string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Issue(cross(cur), payer, amount, dueHeight, memo)
}

// issueNow bills `payer` due at the current height — "due on receipt",
// the earliest legal due height and the shape most tests want.
func issueNow(cur realm, from, payer address, amount int64) int64 {
	return issueAs(cur, from, payer, amount, Height(), "")
}

func payAs(cur realm, from, issuer address, id, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	n := Pay(cross(cur), issuer, id)
	testing.SetOriginSend(nil)
	return n
}

func voidAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Void(cross(cur), id)
}

func releaseAs(cur realm, from, issuer address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Release(cross(cur), issuer, id)
}

func claimAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Claim(cross(cur))
}

func withdrawFeesAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawFees(cross(cur))
}

func balanceOf(a address) int64 { return coinio.HeldAt(a, Denom) }

// tidy voids an invoice if it is open and then releases it, leaving no
// record behind. Used by the tests that create many records.
func tidy(cur realm, issuer address, id int64) {
	if StatusOf(issuer, id) == StatusOpen {
		voidAs(cur, issuer, id)
	}
	releaseAs(cur, rando, issuer, id)
}

// --- issuing: the unfunded property ---

// TestIssueMovesNoCoins is the central product claim, and it is an
// ARITHMETIC claim rather than a prose one. Every other payment realm in
// this portfolio takes custody before a claim on it exists; here the
// obligation exists and the realm holds nothing.
func TestIssueMovesNoCoins(cur realm, t *testing.T) {
	b := begin()
	before := balanceOf(iss1)

	id := issueNow(cur, iss1, pay1, 10_000)

	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, int64(0), Liabilities())
	uassert.Equal(t, b.settled, SettledTotal())
	uassert.Equal(t, before, balanceOf(iss1))
	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))
	assertSolvent(t)

	tidy(cur, iss1, id)
	assertSolvent(t)
}

func TestIssueRecordsTheObligation(cur realm, t *testing.T) {
	begin()
	due := Height() + 500
	id := issueAs(cur, iss1, pay1, 25_000, due, "march retainer")

	payer, amount, paid, dueHeight, issuedAt, status := InvoiceInfo(iss1, id)
	uassert.Equal(t, pay1.String(), payer.String())
	uassert.Equal(t, int64(25_000), amount)
	uassert.Equal(t, int64(0), paid)
	uassert.Equal(t, due, dueHeight)
	uassert.Equal(t, Height(), issuedAt)
	uassert.Equal(t, StatusOpen, status)
	uassert.Equal(t, "march retainer", Memo(iss1, id))
	uassert.True(t, HasInvoice(iss1, id))
	uassert.Equal(t, 1, OpenOf(iss1))
	uassert.Equal(t, 1, RecordsOf(iss1))

	count, invoiced := IssuedOf(iss1)
	uassert.True(t, count >= 1)
	uassert.True(t, invoiced >= 25_000)
	assertSolvent(t)

	tidy(cur, iss1, id)
}

func TestIssueBelowMinimumAborts(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "amount is below MinInvoiceAmount",
		func() { Issue(cross(cur), pay1, MinInvoiceAmount-1, Height(), "") })
	uassert.Equal(t, 0, OpenOf(iss1))
}

func TestIssueRefusesNonCanonicalPayer(cur realm, t *testing.T) {
	begin()

	upper := address(strings.ToUpper(string(pay1)))
	uassert.True(t, upper != pay1)
	// The hazard, measured on this toolchain rather than argued: the bech32
	// decoder lowercases its input BEFORE verifying the checksum, so the
	// all-uppercase spelling of a valid address validates. Without this
	// assertion the test below would pass against a realm whose only guard
	// was IsValid(), and the extra clause would look redundant.
	uassert.True(t, upper.IsValid())

	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur,
		"payer is not a valid address in canonical (lowercase) form",
		func() { Issue(cross(cur), upper, 10_000, Height(), "") })

	// The other half of the same clause needs its own case: an address that
	// is already lowercase passes the canonical test, so only IsValid() can
	// refuse it. A sabotage that drops IsValid() is invisible to the
	// uppercase case above.
	bogus := address("g1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	uassert.False(t, bogus.IsValid())
	uassert.Equal(t, string(bogus), strings.ToLower(string(bogus)))

	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur,
		"payer is not a valid address in canonical (lowercase) form",
		func() { Issue(cross(cur), bogus, 10_000, Height(), "") })

	uassert.Equal(t, 0, RecordsOf(iss1))
	assertSolvent(t)
}

func TestIssueRefusesSelfInvoice(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "an issuer cannot invoice themselves",
		func() { Issue(cross(cur), iss1, 10_000, Height(), "") })
}

// TestIssueRefusesPastDueHeight pins the boundary in both directions. The
// current height is the EARLIEST legal due height, not the first illegal
// one — an invoice due on receipt must be issuable, and it must not be born
// overdue.
func TestIssueRefusesPastDueHeight(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "dueHeight is in the past",
		func() { Issue(cross(cur), pay1, 10_000, Height()-1, "") })

	id := issueAs(cur, iss1, pay1, 10_000, Height(), "")
	uassert.False(t, IsOverdue(iss1, id))
	assertSolvent(t)
	tidy(cur, iss1, id)
}

func TestIssueRefusesOversizeMemo(cur realm, t *testing.T) {
	begin()
	long := strings.Repeat("x", MaxMemoLen+1)
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "memo exceeds MaxMemoLen",
		func() { Issue(cross(cur), pay1, 10_000, Height(), long) })

	// The boundary itself is legal: an off-by-one in the guard would make
	// MaxMemoLen mean MaxMemoLen-1 and nothing above would notice.
	ok := strings.Repeat("x", MaxMemoLen)
	id := issueAs(cur, iss1, pay1, 10_000, Height(), ok)
	uassert.Equal(t, MaxMemoLen, len(Memo(iss1, id)))
	tidy(cur, iss1, id)
}

// TestIssueRejectsStraySend covers the guard that keeps a user's coins from
// becoming sweepable surplus. Issue is not payable, so coins attached to it
// would land at the realm address with nothing crediting them.
func TestIssueRejectsStraySend(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(iss1))
	testing.SetOriginSend(ugnot(5_000))
	testing.IssueCoins(Address(), ugnot(5_000))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { Issue(cross(cur), pay1, 10_000, Height(), "") })
	testing.SetOriginSend(nil)
	uassert.Equal(t, 0, RecordsOf(iss1))
}

func TestVoidReleaseClaimRejectStraySend(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewUserRealm(iss1))
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { Void(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { Claim(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { Release(cross(cur), iss1, id) })

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { WithdrawFees(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { SweepSurplus(cross(cur)) })

	testing.SetOriginSend(nil)
	uassert.Equal(t, StatusOpen, StatusOf(iss1, id))
	tidy(cur, iss1, id)
}

// TestIDsAreGloballyUniqueAndIssuerScoped pins two separate properties
// that a single-issuer test cannot distinguish: ids come from one global
// counter, and the HANDLE is (issuer, id). An id allocated to one issuer
// resolves to nothing under another.
func TestIDsAreGloballyUniqueAndIssuerScoped(cur realm, t *testing.T) {
	begin()
	next := NextID()

	a := issueNow(cur, iss1, pay1, 10_000)
	b := issueNow(cur, iss2, pay1, 10_000)
	uassert.Equal(t, next, a)
	uassert.Equal(t, next+1, b)
	uassert.Equal(t, next+2, NextID())

	uassert.True(t, HasInvoice(iss1, a))
	uassert.True(t, HasInvoice(iss2, b))
	uassert.False(t, HasInvoice(iss2, a))
	uassert.False(t, HasInvoice(iss1, b))
	assertSolvent(t)

	tidy(cur, iss1, a)
	tidy(cur, iss2, b)
}

// TestReleasedIDIsNotReused is why NextID is exported. After a release the
// record is gone, and a caller holding a stale id must be able to tell
// "released" from "never issued".
func TestReleasedIDIsNotReused(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	tidy(cur, iss1, id)

	uassert.False(t, HasInvoice(iss1, id))
	uassert.True(t, id < NextID()) // issued once, so not "never issued"

	next := issueNow(cur, iss1, pay1, 10_000)
	uassert.NotEqual(t, id, next)
	tidy(cur, iss1, next)
}

// --- the stored-record cap: the regression for a defect found pre-compile ---

// TestStoredCapCountsRecordsNotOpenInvoices is the regression for the
// defect this realm shipped with for one draft: the cap counted OPEN
// invoices, while the issuer-scoped getters iterate the issuer's whole
// stored prefix. Settling or voiding frees the open slot but leaves the
// record, so under the old cap an issuer could issue-and-void forever,
// hold `open` at zero, and grow the prefix a consumer's read walks without
// limit.
//
// The test asserts the thing that distinguishes the two designs: a book
// full of FINISHED records is still full.
func TestStoredCapCountsRecordsNotOpenInvoices(cur realm, t *testing.T) {
	begin()

	ids := []int64{}
	for i := 0; i < MaxRecordsPerIssuer; i++ {
		ids = append(ids, issueNow(cur, scratch, pay1, MinInvoiceAmount))
	}
	uassert.Equal(t, MaxRecordsPerIssuer, RecordsOf(scratch))
	uassert.Equal(t, MaxRecordsPerIssuer, OpenOf(scratch))

	testing.SetRealm(testing.NewUserRealm(scratch))
	uassert.AbortsWithMessage(t, cur, "issuer has too many stored invoices",
		func() { Issue(cross(cur), pay1, MinInvoiceAmount, Height(), "") })

	// Void every one of them. `open` goes to zero, which is exactly the
	// state the old cap read as "plenty of room".
	for _, id := range ids {
		voidAs(cur, scratch, id)
	}
	uassert.Equal(t, 0, OpenOf(scratch))
	uassert.Equal(t, MaxRecordsPerIssuer, RecordsOf(scratch))

	testing.SetRealm(testing.NewUserRealm(scratch))
	uassert.AbortsWithMessage(t, cur, "issuer has too many stored invoices",
		func() { Issue(cross(cur), pay1, MinInvoiceAmount, Height(), "") })

	// Release is the ONLY thing that frees a slot, and it frees exactly
	// one. Anyone may call it.
	releaseAs(cur, rando, scratch, ids[0])
	uassert.Equal(t, MaxRecordsPerIssuer-1, RecordsOf(scratch))
	again := issueNow(cur, scratch, pay1, MinInvoiceAmount)
	uassert.Equal(t, MaxRecordsPerIssuer, RecordsOf(scratch))
	assertSolvent(t)

	// Clean up completely: every later test's assertSolvent walks this
	// tree, and a leaked 64-record book would make their failures point
	// at the wrong realm.
	voidAs(cur, scratch, again)
	releaseAs(cur, rando, scratch, again)
	for _, id := range ids[1:] {
		releaseAs(cur, rando, scratch, id)
	}
	uassert.Equal(t, 0, RecordsOf(scratch))
	assertSolvent(t)
}

// TestPrefixIterationIsInNumericIDOrder is the regression for padID. The
// keys are issuer|id, and an UNPADDED decimal sorts lexicographically:
// "10" lands before "9". Any issuer with ten or more records would then be
// walked out of order, which is invisible to a test that stops at nine.
func TestPrefixIterationIsInNumericIDOrder(cur realm, t *testing.T) {
	begin()

	ids := []int64{}
	for i := 0; i < 12; i++ {
		ids = append(ids, issueNow(cur, scratch, pay1, MinInvoiceAmount))
	}

	seen := []int64{}
	eachOf(scratch, func(inv *invoice) bool {
		seen = append(seen, inv.id)
		return false
	})
	uassert.Equal(t, len(ids), len(seen))
	for i := range ids {
		uassert.Equal(t, ids[i], seen[i])
	}

	// And the keys themselves are fixed-width, which is what makes the
	// ordering a property of the key rather than of the ids that happened
	// to be allocated in this run.
	uassert.Equal(t, 19, len(padID(1)))
	uassert.Equal(t, 19, len(padID(1234567890123456789)))
	uassert.True(t, padID(9) < padID(10))
	uassert.True(t, strconv.FormatInt(10, 10) < strconv.FormatInt(9, 10))

	for _, id := range ids {
		tidy(cur, scratch, id)
	}
	uassert.Equal(t, 0, RecordsOf(scratch))
	assertSolvent(t)
}

// --- settling ---

// TestPartialThenFullSettlement is the feature that being unfunded forces.
// Note which figure the fee comes out of: a payment of N reduces the
// outstanding balance by exactly N and credits the ISSUER N minus the fee,
// so "paid in full" never depends on this realm's fee schedule.
func TestPartialThenFullSettlement(cur realm, t *testing.T) {
	b := begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	remaining := payAs(cur, pay1, iss1, id, 6_000)
	uassert.Equal(t, int64(4_000), remaining)
	uassert.Equal(t, int64(4_000), Outstanding(iss1, id))
	uassert.Equal(t, StatusOpen, StatusOf(iss1, id))
	uassert.Equal(t, b.settled+5_940, SettledTotal()) // 6_000 - 1%
	uassert.Equal(t, b.fees+60, FeesAccrued())
	uassert.Equal(t, int64(5_940), BalanceOf(iss1))
	uassert.Equal(t, 1, OpenOf(iss1))
	assertSolvent(t)

	remaining = payAs(cur, pay1, iss1, id, 4_000)
	uassert.Equal(t, int64(0), remaining)
	uassert.Equal(t, int64(0), Outstanding(iss1, id))
	uassert.Equal(t, StatusSettled, StatusOf(iss1, id))
	uassert.Equal(t, int64(9_900), BalanceOf(iss1))
	uassert.Equal(t, b.fees+100, FeesAccrued())

	// Settling frees the OPEN slot but not the stored one.
	uassert.Equal(t, 0, OpenOf(iss1))
	uassert.Equal(t, 1, RecordsOf(iss1))

	// `paid` is the gross the payer sent, not the net the issuer kept.
	_, amount, paid, _, _, _ := InvoiceInfo(iss1, id)
	uassert.Equal(t, amount, paid)
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

func TestPayRefusesWrongPayer(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewUserRealm(pay2))
	testing.SetOriginSend(ugnot(5_000))
	testing.IssueCoins(Address(), ugnot(5_000))
	uassert.AbortsWithMessage(t, cur,
		"only the named payer may pay this invoice",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)

	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))
	tidy(cur, iss1, id)
}

// TestPayRefusesOverpayment: an overpayment would become a donation the
// payer did not choose to make and this realm has no path to return, so it
// is refused and the payer keeps their coins.
func TestPayRefusesOverpayment(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(10_001))
	testing.IssueCoins(Address(), ugnot(10_001))
	uassert.AbortsWithMessage(t, cur,
		"payment exceeds the outstanding balance",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))

	// The boundary is the OUTSTANDING balance, not the face amount: after
	// a partial payment, the face amount is itself an overpayment.
	payAs(cur, pay1, iss1, id, 6_000)
	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(10_000))
	testing.IssueCoins(Address(), ugnot(10_000))
	uassert.AbortsWithMessage(t, cur,
		"payment exceeds the outstanding balance",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(4_000), Outstanding(iss1, id))
	assertSolvent(t)

	voidAs(cur, iss1, id)
	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

// TestMinPaymentWaivedForAnExactSettlement is the load-bearing half of the
// MinPayment clause, and it needs its own test because the refusal case
// below passes against a realm that has no waiver at all. Without the
// waiver an invoice whose outstanding balance has fallen below MinPayment
// could never be closed, and an unpayable remainder is a worse failure
// than dust.
func TestMinPaymentWaivedForAnExactSettlement(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, MinInvoiceAmount+500)
	payAs(cur, pay1, iss1, id, MinPayment)
	uassert.Equal(t, int64(500), Outstanding(iss1, id))
	uassert.True(t, int64(500) < MinPayment)

	// Below MinPayment AND not a settlement: refused.
	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(400))
	testing.IssueCoins(Address(), ugnot(400))
	uassert.AbortsWithMessage(t, cur,
		"payment is below MinPayment and does not settle the invoice",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(500), Outstanding(iss1, id))

	// Below MinPayment but exactly a settlement: accepted.
	uassert.Equal(t, int64(0), payAs(cur, pay1, iss1, id, 500))
	uassert.Equal(t, StatusSettled, StatusOf(iss1, id))
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
}

func TestPayRefusesNonOpenInvoice(cur realm, t *testing.T) {
	begin()

	settled := issueNow(cur, iss1, pay1, MinInvoiceAmount)
	payAs(cur, pay1, iss1, settled, MinInvoiceAmount)
	uassert.Equal(t, StatusSettled, StatusOf(iss1, settled))

	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(MinPayment))
	testing.IssueCoins(Address(), ugnot(MinPayment))
	uassert.AbortsWithMessage(t, cur, "invoice is not open",
		func() { Pay(cross(cur), iss1, settled) })
	testing.SetOriginSend(nil)

	voided := issueNow(cur, iss1, pay1, MinInvoiceAmount)
	voidAs(cur, iss1, voided)

	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(MinPayment))
	testing.IssueCoins(Address(), ugnot(MinPayment))
	uassert.AbortsWithMessage(t, cur, "invoice is not open",
		func() { Pay(cross(cur), iss1, voided) })
	testing.SetOriginSend(nil)
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, settled)
	releaseAs(cur, rando, iss1, voided)
	assertSolvent(t)
}

func TestPayUnknownInvoiceAborts(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(pay1))
	testing.SetOriginSend(ugnot(MinPayment))
	testing.IssueCoins(Address(), ugnot(MinPayment))
	uassert.AbortsWithMessage(t, cur, "unknown invoice",
		func() { Pay(cross(cur), iss1, 999_999) })
	testing.SetOriginSend(nil)
}

// TestPayRefusalCreditsNothing asserts the state a refusal leaves behind
// rather than only the refusal. This harness does NOT roll back realm
// globals on a caught panic, so a realm that credited the ledger before
// validating would show it here — on chain the whole transaction reverts,
// which would hide the ordering defect rather than fix it.
func TestPayRefusalCreditsNothing(cur realm, t *testing.T) {
	b := begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	before := BalanceOf(iss1)

	testing.SetRealm(testing.NewUserRealm(pay2))
	testing.SetOriginSend(ugnot(5_000))
	testing.IssueCoins(Address(), ugnot(5_000))
	uassert.AbortsWithMessage(t, cur,
		"only the named payer may pay this invoice",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)

	uassert.Equal(t, before, BalanceOf(iss1))
	uassert.Equal(t, b.settled, SettledTotal())
	uassert.Equal(t, b.fees, FeesAccrued())
	uassert.Equal(t, int64(0), BalanceOf(pay2))
	_, _, paid, _, _, _ := InvoiceInfo(iss1, id)
	uassert.Equal(t, int64(0), paid)

	tidy(cur, iss1, id)
}

// TestPayRequiresADirectUserCall covers coinio's envelope guard from this
// realm's side. A realm caller has no guaranteed -send envelope, so there
// is nothing to credit; the refusal comes from the primitive, which is
// where the guarantee lives.
func TestPayRequiresADirectUserCall(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/invtest/caller"))
	testing.SetOriginSend(ugnot(5_000))
	testing.IssueCoins(Address(), ugnot(5_000))
	uassert.AbortsContains(t, cur,
		"payment must be a direct EOA call with -send",
		func() { Pay(cross(cur), iss1, id) })
	testing.SetOriginSend(nil)

	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))
	tidy(cur, iss1, id)
}

// --- voiding ---

func TestVoidForgivesTheRemainder(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 6_000)

	voidAs(cur, iss1, id)
	uassert.Equal(t, StatusVoided, StatusOf(iss1, id))
	// Outstanding is zero because a voided invoice owes nothing — that is
	// the point of voiding it.
	uassert.Equal(t, int64(0), Outstanding(iss1, id))
	uassert.Equal(t, int64(0), OutstandingFrom(iss1, pay1))
	uassert.False(t, IsOverdue(iss1, id))
	uassert.Equal(t, 0, OpenOf(iss1))
	uassert.Equal(t, 1, RecordsOf(iss1))

	// The record KEEPS its paid figure, which is what makes it readable
	// afterwards: amount 10_000, paid 6_000, forgiven 4_000.
	_, amount, paid, _, _, _ := InvoiceInfo(iss1, id)
	uassert.Equal(t, int64(10_000), amount)
	uassert.Equal(t, int64(6_000), paid)
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

// TestVoidDoesNotReversePayments states the limitation plainly instead of
// leaving a reader to assume a void is a refund. Coins the payer sent are
// already the issuer's and may already have been claimed; there is no
// mechanism on chain to take them back.
func TestVoidDoesNotReversePayments(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 6_000)
	uassert.Equal(t, int64(5_940), BalanceOf(iss1))

	payerBefore := balanceOf(pay1)
	voidAs(cur, iss1, id)

	uassert.Equal(t, int64(5_940), BalanceOf(iss1)) // still the issuer's
	uassert.Equal(t, payerBefore, balanceOf(pay1))  // nothing came back
	assertSolvent(t)

	// And the issuer can still take it out after voiding.
	uassert.Equal(t, int64(5_940), claimAs(cur, iss1))
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

// TestVoidByAStrangerCannotFindTheInvoice: Void takes only an id and keys
// the lookup by the CALLER, so a stranger's Void(id) resolves under their
// own prefix and finds nothing. The refusal message is "unknown invoice"
// rather than an authorization error, and that is worth pinning — a reader
// debugging it needs to know the key is (caller, id).
func TestVoidByAStrangerCannotFindTheInvoice(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "unknown invoice",
		func() { Void(cross(cur), id) })

	// Not even the payer may void their own bill — only the issuer forgives.
	testing.SetRealm(testing.NewUserRealm(pay1))
	uassert.AbortsWithMessage(t, cur, "unknown invoice",
		func() { Void(cross(cur), id) })

	uassert.Equal(t, StatusOpen, StatusOf(iss1, id))
	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))
	tidy(cur, iss1, id)
}

func TestVoidRefusesNonOpenInvoice(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, MinInvoiceAmount)
	voidAs(cur, iss1, id)

	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "invoice is not open",
		func() { Void(cross(cur), id) })

	settled := issueNow(cur, iss1, pay1, MinInvoiceAmount)
	payAs(cur, pay1, iss1, settled, MinInvoiceAmount)
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "invoice is not open",
		func() { Void(cross(cur), settled) })
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	releaseAs(cur, rando, iss1, settled)
}

// --- releasing ---

// TestReleaseRefusesAnOpenInvoice is what makes Release safe to leave
// permissionless: it can never destroy an outstanding obligation.
func TestReleaseRefusesAnOpenInvoice(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "invoice is still open",
		func() { Release(cross(cur), iss1, id) })

	// Not even the issuer may skip the Void, because the Void is what
	// leaves an event saying the debt was forgiven.
	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "invoice is still open",
		func() { Release(cross(cur), iss1, id) })

	// A partly-paid invoice is still open.
	payAs(cur, pay1, iss1, id, 6_000)
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "invoice is still open",
		func() { Release(cross(cur), iss1, id) })
	uassert.True(t, HasInvoice(iss1, id))
	assertSolvent(t)

	voidAs(cur, iss1, id)
	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

func TestReleaseIsPermissionlessAndRemovesTheRecord(cur realm, t *testing.T) {
	b := begin()
	id := issueNow(cur, iss1, pay1, MinInvoiceAmount)
	voidAs(cur, iss1, id)
	uassert.Equal(t, b.records+1, Records())

	// A stranger, not the issuer: the chain refunds the freed deposit to
	// whoever calls, which is the incentive this relies on.
	releaseAs(cur, rando, iss1, id)
	uassert.Equal(t, b.records, Records())
	uassert.False(t, HasInvoice(iss1, id))
	uassert.Equal(t, 0, RecordsOf(iss1))

	// Every other accessor panics on a released record. These are LOCAL
	// calls with no realm parameter, so the panic never crosses a boundary
	// and PanicsWithMessage is the right family — see the harness notes.
	uassert.PanicsWithMessage(t, cur, "unknown invoice", func() { InvoiceInfo(iss1, id) })
	uassert.PanicsWithMessage(t, cur, "unknown invoice", func() { Outstanding(iss1, id) })
	uassert.PanicsWithMessage(t, cur, "unknown invoice", func() { StatusOf(iss1, id) })
	uassert.PanicsWithMessage(t, cur, "unknown invoice", func() { Memo(iss1, id) })
	uassert.PanicsWithMessage(t, cur, "unknown invoice", func() { IsOverdue(iss1, id) })

	// HasInvoice is the one that does not, which is what makes it usable
	// as an existence probe.
	uassert.False(t, HasInvoice(iss1, id))
	assertSolvent(t)
}

// --- claiming and fees ---

// TestClaimMovesRealCoins asserts the balance delta, not only the counter.
// A realm that debits the ledger and never pays out would satisfy the
// counter assertions and silently turn an issuer's balance into sweepable
// surplus.
func TestClaimMovesRealCoins(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 10_000)

	before := balanceOf(iss1)
	heldBefore := Held()
	got := claimAs(cur, iss1)

	uassert.Equal(t, int64(9_900), got)
	uassert.Equal(t, before+9_900, balanceOf(iss1))
	uassert.Equal(t, heldBefore-9_900, Held())
	uassert.Equal(t, int64(0), BalanceOf(iss1))
	assertSolvent(t)

	testing.SetRealm(testing.NewUserRealm(iss1))
	uassert.AbortsWithMessage(t, cur, "no balance to claim",
		func() { Claim(cross(cur)) })

	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

func TestClaimWithNoBalanceAborts(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "no balance to claim",
		func() { Claim(cross(cur)) })
}

// TestWithdrawFeesGoesToTheCollectorWhoeverCalls: anyone may call it, and
// the destination is a compile-time constant, so the caller cannot
// influence where the coins go.
func TestWithdrawFeesGoesToTheCollectorWhoeverCalls(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "no fees accrued",
		func() { WithdrawFees(cross(cur)) })

	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 10_000)
	uassert.Equal(t, int64(100), FeesAccrued())

	collectorBefore := balanceOf(FeeCollector)
	randoBefore := balanceOf(rando)
	got := withdrawFeesAs(cur, rando)

	uassert.Equal(t, int64(100), got)
	uassert.Equal(t, collectorBefore+100, balanceOf(FeeCollector))
	uassert.Equal(t, randoBefore, balanceOf(rando)) // not to the caller
	uassert.Equal(t, int64(0), FeesAccrued())
	assertSolvent(t)

	claimAs(cur, iss1)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

// TestFeeIsFlooredInTheIssuersFavour pins the rounding direction. On an
// amount below the fee denominator the fee floors to zero, which is why
// MinInvoiceAmount exists: a smaller invoice would be fee-free by accident
// rather than by design.
func TestFeeIsFlooredInTheIssuersFavour(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, MinInvoiceAmount)

	// 1_099 * 100 / 10_000 = 10.99 -> 10, and the issuer keeps the 0.99.
	payAs(cur, pay1, iss1, id, 1_000)
	uassert.Equal(t, int64(990), BalanceOf(iss1))
	uassert.Equal(t, int64(10), FeesAccrued())
	uassert.Equal(t, int64(1_000), BalanceOf(iss1)+FeesAccrued())
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
}

// TestSweepSurplusRefusesWhenThereIsNone: coinio.Sweep panics without a
// positive surplus, and the reserve passed is the realm's full liability,
// so a sweep can never reach a coin an issuer is owed.
func TestSweepSurplusRefusesWhenThereIsNone(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 10_000)
	uassert.Equal(t, int64(0), Surplus())
	uassert.Equal(t, Held(), Liabilities())

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsContains(t, cur, "no surplus",
		func() { SweepSurplus(cross(cur)) })
	uassert.Equal(t, int64(10_000), Liabilities())
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
}

// TestSweepSurplusCannotReachALiability force-sends coins the way a
// force-send actually arrives — straight to the realm address, crediting
// nothing — and then sweeps. Exactly the stray amount leaves, and every
// coin an issuer is owed stays.
func TestSweepSurplusCannotReachALiability(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 10_000)

	testing.IssueCoins(Address(), ugnot(777))
	uassert.Equal(t, int64(777), Surplus())

	collectorBefore := balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(rando))
	swept := SweepSurplus(cross(cur))

	uassert.Equal(t, int64(777), swept)
	uassert.Equal(t, collectorBefore+777, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), Surplus())
	uassert.Equal(t, int64(10_000), Liabilities())
	uassert.Equal(t, int64(9_900), BalanceOf(iss1))
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
	assertSolvent(t)
}

// --- the overdue predicate: this realm's integration surface ---

// TestIsOverdueIsStrictlyAfterTheDueHeight tests the pure function
// directly, over a table. It is the one piece of this realm whose
// correctness is independent of the chain, and a pure function is cheapest
// to pin exhaustively — including the one state the entrypoints cannot
// reach (open and fully paid), which exists only as a defensive clause.
func TestIsOverdueIsStrictlyAfterTheDueHeight(cur realm, t *testing.T) {
	open := func(amount, paid, due int64) *invoice {
		return &invoice{amount: amount, paid: paid, dueHeight: due, status: StatusOpen}
	}

	// AT the due height it is due but not yet late. That is what lets
	// dueHeight == issue height mean "due on receipt" without being born
	// overdue, and it is the boundary an off-by-one would move.
	uassert.False(t, isOverdue(open(10_000, 0, 100), 99))
	uassert.False(t, isOverdue(open(10_000, 0, 100), 100))
	uassert.True(t, isOverdue(open(10_000, 0, 100), 101))

	// Partly paid is still overdue for the remainder.
	uassert.True(t, isOverdue(open(10_000, 6_000, 100), 101))

	// Fully paid is not, even with the status left open. Pay flips the
	// status in the same transaction so this state is unreachable through
	// the entrypoints; the clause is defence in depth and is tested as
	// such, because an unreachable clause nothing exercises is the same
	// artifact as no clause at all.
	uassert.False(t, isOverdue(open(10_000, 10_000, 100), 101))

	// Neither settled nor voided is ever overdue.
	settled := open(10_000, 10_000, 100)
	settled.status = StatusSettled
	uassert.False(t, isOverdue(settled, 999))
	voided := open(10_000, 0, 100)
	voided.status = StatusVoided
	uassert.False(t, isOverdue(voided, 999))
}

func TestInvoiceGoesOverdueAtTheNextHeight(cur realm, t *testing.T) {
	begin()
	due := Height() + 10
	id := issueAs(cur, iss1, pay1, 10_000, due, "")

	uassert.False(t, IsOverdue(iss1, id))
	uassert.Equal(t, int64(0), OverdueFrom(iss1, pay1))
	uassert.False(t, HasOverdueFrom(iss1, pay1))

	// SkipHeights REPLACES the whole context, so nothing may be staged
	// across it — see the harness notes.
	testing.SkipHeights(10)
	uassert.Equal(t, due, Height())
	uassert.False(t, IsOverdue(iss1, id)) // at the due height: not yet late

	testing.SkipHeights(1)
	uassert.True(t, IsOverdue(iss1, id))
	uassert.Equal(t, int64(10_000), OverdueFrom(iss1, pay1))
	uassert.True(t, HasOverdueFrom(iss1, pay1))

	// Paying it off clears the overdue state even though the deadline has
	// passed: the predicate is about the DEBT, not about punctuality.
	payAs(cur, pay1, iss1, id, 10_000)
	uassert.False(t, IsOverdue(iss1, id))
	uassert.Equal(t, int64(0), OverdueFrom(iss1, pay1))
	uassert.False(t, HasOverdueFrom(iss1, pay1))
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
}

// TestOverdueIsScopedToTheIssuer is the argument of the package doc made
// mechanical. Anyone may bill anyone, so an aggregate over all issuers
// would be the sum of every stranger's self-reported assertion. These
// getters answer "what does this payer owe THIS issuer", and a second
// issuer's claim against the same payer must not appear in the first
// issuer's answer.
func TestOverdueIsScopedToTheIssuer(cur realm, t *testing.T) {
	begin()
	mine := issueAs(cur, iss1, pay1, 10_000, Height(), "")
	theirs := issueAs(cur, iss2, pay1, 50_000, Height(), "")
	other := issueAs(cur, iss1, pay2, 7_000, Height(), "")

	testing.SkipHeights(1)

	uassert.Equal(t, int64(10_000), OutstandingFrom(iss1, pay1))
	uassert.Equal(t, int64(10_000), OverdueFrom(iss1, pay1))
	uassert.True(t, HasOverdueFrom(iss1, pay1))

	uassert.Equal(t, int64(50_000), OutstandingFrom(iss2, pay1))
	uassert.Equal(t, int64(7_000), OutstandingFrom(iss1, pay2))

	// A stranger who has billed nobody sees nothing, and an issuer sees
	// nothing for a payer they never billed.
	uassert.Equal(t, int64(0), OutstandingFrom(rando, pay1))
	uassert.Equal(t, int64(0), OverdueFrom(rando, pay1))
	uassert.False(t, HasOverdueFrom(rando, pay1))
	uassert.Equal(t, int64(0), OutstandingFrom(iss2, pay2))

	// Voiding one issuer's claim leaves the other's standing.
	voidAs(cur, iss1, mine)
	uassert.Equal(t, int64(0), OverdueFrom(iss1, pay1))
	uassert.Equal(t, int64(50_000), OutstandingFrom(iss2, pay1))
	assertSolvent(t)

	tidy(cur, iss1, mine)
	tidy(cur, iss2, theirs)
	tidy(cur, iss1, other)
	assertSolvent(t)
}

// TestIssuerScopedGettersSkipFinishedRecords is the other half of the
// stored-record cap: the getters walk the issuer's whole prefix, finished
// records included, and must count only what is still owed. A sum that
// included settled or voided records would report a debt that does not
// exist.
func TestIssuerScopedGettersSkipFinishedRecords(cur realm, t *testing.T) {
	begin()
	settled := issueAs(cur, iss1, pay1, 10_000, Height(), "")
	voided := issueAs(cur, iss1, pay1, 20_000, Height(), "")
	live := issueAs(cur, iss1, pay1, 30_000, Height(), "")

	payAs(cur, pay1, iss1, settled, 10_000)
	voidAs(cur, iss1, voided)
	testing.SkipHeights(1)

	uassert.Equal(t, 3, RecordsOf(iss1))
	uassert.Equal(t, 1, OpenOf(iss1))
	uassert.Equal(t, int64(30_000), OutstandingFrom(iss1, pay1))
	uassert.Equal(t, int64(30_000), OverdueFrom(iss1, pay1))
	assertSolvent(t)

	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	tidy(cur, iss1, settled)
	tidy(cur, iss1, voided)
	tidy(cur, iss1, live)
	assertSolvent(t)
}

// --- render ---

func TestRenderTotals(cur realm, t *testing.T) {
	begin()
	id := issueNow(cur, iss1, pay1, 10_000)
	payAs(cur, pay1, iss1, id, 6_000)

	out := Render("")
	uassert.True(t, strings.Contains(out, "# invoices"))
	uassert.True(t, strings.Contains(out, "| settled, unclaimed | 5940 ugnot |"))
	uassert.True(t, strings.Contains(out, "| fees accrued | 60 ugnot |"))
	// The warning the package doc insists on is in the rendered page, not
	// only in the source: a reader of gnoweb is exactly the reader who
	// might mistake an unpaid invoice for a verified debt.
	uassert.True(t, strings.Contains(out, "unverified claim by its issuer"))

	voidAs(cur, iss1, id)
	claimAs(cur, iss1)
	withdrawFeesAs(cur, rando)
	releaseAs(cur, rando, iss1, id)
}

func TestRenderIssuerBook(cur realm, t *testing.T) {
	begin()
	id := issueAs(cur, iss1, pay1, 10_000, Height(), "march retainer")

	out := Render(iss1.String())
	uassert.True(t, strings.Contains(out, "## Book of "+iss1.String()))
	uassert.True(t, strings.Contains(out, "stored: 1/"+strconv.Itoa(MaxRecordsPerIssuer)))
	uassert.True(t, strings.Contains(out, pay1.String()))
	uassert.True(t, strings.Contains(out, "march retainer"))
	uassert.True(t, strings.Contains(out, StatusOpen))

	testing.SkipHeights(1)
	out = Render(iss1.String())
	uassert.True(t, strings.Contains(out, "OVERDUE"))

	// An address with no record says so rather than rendering an empty
	// table, which would read as "this issuer has no outstanding bills".
	out = Render(rando.String())
	uassert.True(t, strings.Contains(out, "No issuer record at that address"))

	tidy(cur, iss1, id)
}

// TestRenderEscapesTheCallerSuppliedPath covers the OTHER sanitize call site.
// It was missing until a sabotage of `sanitize.InlineText(path)` ran green
// over the whole suite: the memo column had a regression test and the heading
// had none.
//
// The reachability is the part worth stating, because the lazy reading is
// that `path` must be a real issuer address to get this far and an address
// cannot carry markdown. It need not. Render writes the heading BEFORE it
// looks the issuer up, so an arbitrary path reaches the output and only
// afterwards falls through to "No issuer record at that address". A path is
// whatever a gnoweb URL carries.
//
// InlineText rather than TableCell here, and that is slot-matching too: this
// text lands in a `## ` heading, not between two pipes.
func TestRenderEscapesTheCallerSuppliedPath(cur realm, t *testing.T) {
	begin()

	// Inline emphasis is escaped...
	out := Render("a*b*c")
	uassert.True(t, strings.Contains(out, "a\\*b\\*c"))
	uassert.False(t, strings.Contains(out, "## Book of a*b*c"))

	// ...and a newline is folded to a space rather than ending the
	// heading, which is what would otherwise let a path open a new
	// top-level construct of its own.
	out = Render("x\n## Injected")
	uassert.False(t, strings.Contains(out, "\n## Injected"))

	// The fall-through still happens: escaping the heading does not turn
	// an unknown issuer into a rendered book.
	uassert.True(t, strings.Contains(out, "No issuer record at that address"))
}

// TestRenderEscapesAMemoOutOfItsTableCell is the slot-matching regression.
// The memo is caller-supplied free text landing between two `|` column
// delimiters; an unescaped pipe there opens a new column and shifts every
// column to its right. InlineText — the right helper for a heading, and
// what this realm used at first — does NOT escape the pipe.
func TestRenderEscapesAMemoOutOfItsTableCell(cur realm, t *testing.T) {
	begin()
	id := issueAs(cur, iss1, pay1, 10_000, Height(), "a|b *c* `d`")

	out := Render(iss1.String())
	uassert.True(t, strings.Contains(out, `a\|b`))
	uassert.False(t, strings.Contains(out, "| a|b"))
	// The stored memo is untouched: sanitizing at the write boundary would
	// make the record disagree with what the issuer actually wrote.
	uassert.Equal(t, "a|b *c* `d`", Memo(iss1, id))

	tidy(cur, iss1, id)
}

// TestRenderTruncatesAMemoOnARuneBoundary: cutting a multi-byte rune in
// half emits invalid UTF-8. The sibling test below covers the ORDERING
// half of the same claim — this one cannot, and said it could until the
// sabotage sweep measured it.
func TestRenderTruncatesAMemoOnARuneBoundary(cur realm, t *testing.T) {
	// 60 three-byte runes: over the 48-rune display bound, and a byte-wise
	// cut would land mid-rune.
	long := strings.Repeat("é", 60)
	uassert.Equal(t, 120, len(long))
	uassert.Equal(t, 60, len([]rune(long)))

	got := cell(long)
	uassert.True(t, strings.HasSuffix(got, "…"))
	uassert.Equal(t, 49, len([]rune(got)))
	// Round-tripping through []rune is lossless only if every rune
	// survived: a truncation at a byte boundary would have produced a
	// replacement character here.
	uassert.False(t, strings.Contains(got, "�"))

	// A short memo is passed through unchanged apart from escaping.
	uassert.Equal(t, "plain", cell("plain"))
	uassert.False(t, strings.Contains(cell("plain"), "…"))
}

// TestRenderTruncatesBeforeEscapingNotAfter covers the ORDERING half of
// cell()'s claim. It exists because the test above asserted one half while
// its comment claimed both, and a sabotage that reversed the order ran
// GREEN over all 43 tests.
//
// The `é` case cannot distinguish the two orders: escaping leaves `é`
// untouched, so escape-then-truncate and truncate-then-escape produce the
// same 49 runes. The discriminator has to be a memo that the escape step
// LENGTHENS ACROSS the bound.
//
// 24 pipes behind one letter is 25 runes — inside the 48-rune display
// bound, so the correct order never truncates it. Escape first and the
// same memo is 49 runes, one over, and the cut falls between the `\` and
// the `|` of the last pair: the cell ends in a bare backslash, which in a
// GFM table escapes whatever the renderer emits next instead of the pipe
// it was written for.
func TestRenderTruncatesBeforeEscapingNotAfter(cur realm, t *testing.T) {
	memo := "a" + strings.Repeat("|", 24)
	uassert.Equal(t, 25, len([]rune(memo)))

	got := cell(memo)

	// Every pipe survives, escaped, and nothing was cut: 1 + 24*2 = 49.
	uassert.Equal(t, "a"+strings.Repeat("\\|", 24), got)
	uassert.Equal(t, 49, len([]rune(got)))
	uassert.False(t, strings.Contains(got, "…"))

	// The dangling-backslash property, asserted as a property rather than
	// as a golden string: no backslash stands alone.
	r := []rune(got)
	for i := 0; i < len(r); i++ {
		if r[i] == '\\' {
			uassert.True(t, i+1 < len(r))
			if i+1 < len(r) {
				uassert.Equal(t, "|", string(r[i+1]))
			}
		}
	}
}

// --- the arithmetic that distinguishes this realm from every sibling ---

// TestUnfundedInvariantHoldsAcrossTheWholeLifecycle walks one invoice from
// issue to release and asserts at every step that the realm holds exactly
// what it owes and not a coin more. The figure to watch is the one that
// stays ZERO while an obligation of 10_000 exists: that is the whole
// product.
func TestUnfundedInvariantHoldsAcrossTheWholeLifecycle(cur realm, t *testing.T) {
	begin()
	uassert.Equal(t, int64(0), Liabilities())

	id := issueNow(cur, iss1, pay1, 10_000)
	uassert.Equal(t, int64(10_000), Outstanding(iss1, id))
	uassert.Equal(t, int64(0), Held())       // the obligation exists...
	uassert.Equal(t, int64(0), Liabilities()) // ...and the realm owes nothing
	assertSolvent(t)

	payAs(cur, pay1, iss1, id, 4_000)
	uassert.Equal(t, int64(4_000), Held())
	uassert.Equal(t, int64(4_000), Liabilities())
	assertSolvent(t)

	payAs(cur, pay1, iss1, id, 6_000)
	uassert.Equal(t, int64(10_000), Held())
	uassert.Equal(t, int64(10_000), Liabilities())
	uassert.Equal(t, int64(0), Surplus())
	assertSolvent(t)

	claimAs(cur, iss1)
	uassert.Equal(t, int64(100), Held())
	uassert.Equal(t, int64(100), Liabilities())
	assertSolvent(t)

	withdrawFeesAs(cur, rando)
	uassert.Equal(t, int64(0), Held())
	uassert.Equal(t, int64(0), Liabilities())
	assertSolvent(t)

	releaseAs(cur, rando, iss1, id)
	uassert.Equal(t, 0, RecordsOf(iss1))
	assertSolvent(t)
}

// TestAddressIsStableAndNotTheCollector guards the two address facts a
// reader of a deployment record needs. The realm's own address is
// path-derived, so it is NOT evidence of a deploy; and it must never equal
// FeeCollector, or a sweep would be a no-op that looks like a payout.
func TestAddressIsStableAndNotTheCollector(cur realm, t *testing.T) {
	begin()
	uassert.True(t, Address().IsValid())
	uassert.Equal(t, Address().String(), Address().String())
	uassert.True(t, Address() != FeeCollector)
	uassert.True(t, FeeCollector.IsValid())
	uassert.Equal(t, string(FeeCollector), strings.ToLower(string(FeeCollector)))
}

// TestCheckedAddDetectsOverflow tests the helper directly, as a pure
// function, because its one CALL SITE is unreachable from a test: tripping
// the guard in Issue needs an issuer's lifetime total within one invoice of
// int64 max, and MinInvoiceAmount-sized invoices would take ~9.2e15 calls to
// build it.
//
// That is exactly why it needs this test rather than being written off as
// defensive. A sabotage that deleted the overflow condition entirely ran
// GREEN over the whole suite — the guard and no guard were indistinguishable,
// which is the same artifact as having no guard at all.
//
// Both directions, because the condition has two clauses and either can be
// dropped without the other noticing.
func TestCheckedAddDetectsOverflow(cur realm, t *testing.T) {
	const max = int64(9223372036854775807)
	const min = int64(-9223372036854775808)

	// Ordinary sums are returned unchanged.
	v, ok := checkedAdd(2, 3)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5), v)

	v, ok = checkedAdd(max, 0)
	uassert.True(t, ok)
	uassert.Equal(t, max, v)

	// Positive overflow: b > 0 and the sum wrapped below a.
	v, ok = checkedAdd(max, 1)
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)

	v, ok = checkedAdd(max, max)
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)

	// Negative overflow: b < 0 and the sum wrapped above a. This half is
	// unreachable through Issue, which only ever adds a positive amount,
	// and is tested because the helper is a general one and the clause
	// exists.
	v, ok = checkedAdd(min, -1)
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)

	// The boundary itself is NOT an overflow and must not be rejected.
	v, ok = checkedAdd(max-1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, max, v)

	v, ok = checkedAdd(min+1, -1)
	uassert.True(t, ok)
	uassert.Equal(t, min, v)
}
