package payroll

// Regression tests for the finding of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W4C-1, which
// two independent reviewers reported separately (wave 4 C as W4C-1, wave 4 D
// as W4D-3). Each reviewer's test was written to FAIL on v1's bytes; here
// each is ported to assert the fixed behaviour.
//
// Three tests are PINS rather than regressions: they pass on v1 too, and
// they exist so that a later change to what they pin is a deliberate one.
//   - the lowercase guard v1 already had still refuses an uppercase spelling,
//     including the uppercase spelling of this realm's own address;
//   - every entrypoint that takes an address only to LOOK UP a position
//     fails closed on a non-canonical spelling, which is why Hire's employee
//     is the only address argument that needs a guard;
//   - W4C-2 is NOT fixed (it would change what the application is): a
//     stranger may still settle and release an ended position.
//
// This file sorts after payroll_test.gno, whose tests make absolute
// assertions about shared realm state; every pool, position, balance and
// fee created here is drained before the test ends.

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	a12Boss     = testutils.TestAddress("a12prboss")
	a12Emp      = testutils.TestAddress("a12premp")
	a12Stranger = testutils.TestAddress("a12prstranger")
	a12Boss2    = testutils.TestAddress("a12prboss2")
)

func a12Upper(a address) address { return address(strings.ToUpper(string(a))) }

// --- W4C-1: this realm as the employee ---

// W4C-1, wave 4 C's case. v1 opened the position; one period later anyone's
// Accrue debited the employer's pool and credited ledger[Address()], which
// no caller can Claim and which sits inside Liabilities(), out of
// SweepSurplus's reach. v2 refuses the hire before any state moves.
func TestAudit202612_W4C1_HireRefusesRealmSelf(cur realm, t *testing.T) {
	b := begin()
	me := Address()
	fundAs(cur, a12Boss, MinFunding)
	start := Height()
	open := OpenPositions()

	testing.SetRealm(testing.NewUserRealm(a12Boss))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the employee", func() {
		Hire(cross(cur), me, 1_000, MinPeriodBlocks, start, OpenEnded)
	}, "W4C-1: Hire must refuse the realm's own address as employee")

	uassert.False(t, HasPosition(a12Boss, me), "no position was recorded")
	uassert.Equal(t, 0, RosterOf(a12Boss), "no roster slot was taken")
	uassert.Equal(t, open, OpenPositions())
	uassert.Equal(t, MinFunding, PoolOf(a12Boss), "the pool is untouched")
	uassert.Equal(t, int64(0), BalanceOf(me))

	// Only reached on v1's bytes: undo the accepted hire before anything
	// accrues, so the rest of the suite is unaffected.
	if HasPosition(a12Boss, me) {
		terminateAs(cur, a12Boss, me)
		releaseAs(cur, a12Stranger, a12Boss, me)
	}

	// Positive control: the same employer, the same terms, a real employee.
	// The position opens, one period accrues, and the employee is paid.
	hireAs(cur, a12Boss, a12Emp, 1_000, MinPeriodBlocks, start, OpenEnded)
	uassert.True(t, HasPosition(a12Boss, a12Emp))
	testing.SkipHeights(MinPeriodBlocks)
	uassert.Equal(t, int64(1_000), accrueAs(cur, a12Stranger, a12Boss, a12Emp))
	uassert.Equal(t, int64(990), BalanceOf(a12Emp))
	uassert.Equal(t, int64(990), claimAs(cur, a12Emp), "the named employee can claim")
	uassert.Equal(t, MinFunding-1_000, PoolOf(a12Boss))

	cleanup(cur, a12Boss, a12Emp)
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// The refusal does not depend on the position's terms: a fixed-term
// position starting in the future, and the largest salary the pool can pay,
// are refused the same way. (A self check scoped to one term shape would
// pass the two tests around this one, which both open-end at "now".)
func TestAudit202612_W4C1_SelfRefusedOnAnyTerms(cur realm, t *testing.T) {
	b := begin()
	me := Address()
	fundAs(cur, a12Boss2, 3*MinFunding)
	start := Height() + 50

	testing.SetRealm(testing.NewUserRealm(a12Boss2))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the employee", func() {
		Hire(cross(cur), me, MinPerPeriod, 3*MinPeriodBlocks, start, start+9*MinPeriodBlocks)
	})
	if HasPosition(a12Boss2, me) { // v1 only: nothing can accrue before start
		terminateAs(cur, a12Boss2, me)
		releaseAs(cur, a12Stranger, a12Boss2, me)
	}
	testing.SetRealm(testing.NewUserRealm(a12Boss2))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the employee", func() {
		Hire(cross(cur), me, 3*MinFunding, MinPeriodBlocks, Height(), OpenEnded)
	})
	if HasPosition(a12Boss2, me) { // v1 only
		terminateAs(cur, a12Boss2, me)
		releaseAs(cur, a12Stranger, a12Boss2, me)
	}
	uassert.Equal(t, 0, RosterOf(a12Boss2))
	drain(cur, a12Boss2, a12Emp)
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// RealmPath names this realm (v2), and the address it derives is the one the
// self check compares against. payslips v1 builds its links from v1's
// RealmPath; a v2 left carrying v1's path would point a consumer's links at
// v1 while this realm's own Address() is v2's.
func TestAudit202612_RealmPathMatchesSelf(t *testing.T) {
	uassert.Equal(t, "/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/payroll/v2", RealmPath)
	uassert.Equal(t, chain.PackageAddress("gno.land"+RealmPath), Address())
}

// W4D-3, wave 4 D's report of the same defect, ported with its shape kept:
// the refusal is now asserted by message rather than "any abort", and the
// block that measures the stranded credit runs only on v1's bytes, where the
// position opens.
func TestAudit202612_W4D3_HireRefusesRealmSelf(cur realm, t *testing.T) {
	b := begin()
	boss := testutils.TestAddress("w4dprboss")
	me := Address()

	fundAs(cur, boss, 10*MinFunding)
	start := Height()
	testing.SetRealm(testing.NewUserRealm(boss))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the employee", func() {
		Hire(cross(cur), me, MinFunding, MinPeriodBlocks, start, OpenEnded)
	}, "W4D-3: Hire must refuse the realm's own address as employee")

	if HasPosition(boss, me) {
		testing.SkipHeights(MinPeriodBlocks)
		begin()
		gross := accrueAs(cur, rando, boss, me)
		uassert.Equal(t, MinFunding, gross)

		stuck := BalanceOf(me)
		uassert.Equal(t, int64(0), stuck,
			"W4D-3: accrued pay credited to the realm's own address is claimable by nobody")
		// It is counted as a liability, so SweepSurplus cannot recover it.
		uassert.Equal(t, TotalPooled()+AccruedTotal()+FeesAccrued(), Liabilities())

		// --- restore ---
		terminateAs(cur, boss, me)
		releaseAs(cur, rando, boss, me)
		if stuck > 0 {
			ledger.MustWithdraw(me.String(), stuck) // cleanup only
		}
	}
	drain(cur, boss, rando)
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// --- pins ---

// The lowercase guard is v1's and is kept. The uppercase spelling of this
// realm's own address is refused by it, before the self check is reached,
// so the self check cannot be walked around by respelling. The lowercase
// spelling reaches the self check. (Passes on v1 for the first half only.)
func TestAudit202612_CanonicalGuardKept_UppercaseSelfRefused(cur realm, t *testing.T) {
	begin()
	me := Address()
	up := a12Upper(me)
	if !up.IsValid() || up == me {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	fundAs(cur, a12Boss, MinFunding)
	start := Height()

	testing.SetRealm(testing.NewUserRealm(a12Boss))
	uassert.AbortsWithMessage(t, cur,
		"employee is not a valid address in canonical (lowercase) form", func() {
			Hire(cross(cur), up, 1_000, MinPeriodBlocks, start, OpenEnded)
		})
	testing.SetRealm(testing.NewUserRealm(a12Boss))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the employee", func() {
		Hire(cross(cur), me, 1_000, MinPeriodBlocks, start, OpenEnded)
	})
	uassert.Equal(t, 0, RosterOf(a12Boss))
	// Reached only when a guard is missing (v1's bytes, or a planted
	// defect): remove whatever was opened so later tests see a clean roster.
	for _, who := range []address{up, me} {
		if HasPosition(a12Boss, who) {
			terminateAs(cur, a12Boss, who)
			releaseAs(cur, a12Stranger, a12Boss, who)
		}
	}
	drain(cur, a12Boss, a12Emp)
	assertSolvent(t)
}

// Every entrypoint that takes an address only to LOOK UP a position or an
// employer — Accrue, Terminate, Release — fails closed on the uppercase
// spelling of a real party, because positions are only ever keyed by
// canonical values. That is the reason Hire's employee is the one address
// argument this realm guards. Pins v1 behaviour, unchanged.
func TestAudit202612_LookupArgumentsFailClosed(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, a12Boss, MinFunding)
	start := hireNow(cur, a12Boss, a12Emp, 1_000, MinPeriodBlocks)
	testing.SkipHeights(start + MinPeriodBlocks - Height())
	upBoss, upEmp := a12Upper(a12Boss), a12Upper(a12Emp)

	testing.SetRealm(testing.NewUserRealm(a12Stranger))
	uassert.AbortsWithMessage(t, cur, "unknown position", func() {
		Accrue(cross(cur), upBoss, a12Emp)
	})
	testing.SetRealm(testing.NewUserRealm(a12Stranger))
	uassert.AbortsWithMessage(t, cur, "unknown position", func() {
		Accrue(cross(cur), a12Boss, upEmp)
	})
	testing.SetRealm(testing.NewUserRealm(a12Boss))
	uassert.AbortsWithMessage(t, cur, "unknown position", func() {
		Terminate(cross(cur), upEmp)
	})
	testing.SetRealm(testing.NewUserRealm(a12Stranger))
	uassert.AbortsWithMessage(t, cur, "unknown position", func() {
		Release(cross(cur), upBoss, a12Emp)
	})
	uassert.False(t, HasPosition(upBoss, a12Emp))
	uassert.False(t, HasPosition(a12Boss, upEmp))
	uassert.Equal(t, int64(0), PoolOf(upBoss))
	uassert.Equal(t, int64(1), DuePeriods(a12Boss, a12Emp), "the real position is untouched")

	cleanup(cur, a12Boss, a12Emp)
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// --- W4C-2: NOT fixed (known limit) ---

// W4C-2 (INFO, "arguably YELLOW"). Accrue and Release are both
// permissionless, so once a fixed-term (or terminated) position has nothing
// due, a stranger can settle it and delete the record, and is refunded the
// freed storage deposit for doing so. r/payslips reads positions to publish
// a payslip, so the employer's final payslip can be pre-empted. v2 does not
// change this: it is payroll's documented two-step termination, where
// Release is the tidy-up with a refund incentive, and making Release
// employer-only or delaying it would change what the application is. The
// employee is not harmed in coins — the settled pay is in their balance and
// claimable — which this test asserts. The audit's version of this test
// lives in payslips and asserted the opposite.
func TestAudit202612_W4C2_KnownLimit_StrangerSettlesAndReleases(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, a12Boss, 2_000_000)
	start := Height()
	hireAs(cur, a12Boss, a12Emp, 1_000_000, MinPeriodBlocks, start, start+2*MinPeriodBlocks)

	testing.SkipHeights(2 * MinPeriodBlocks)
	uassert.Equal(t, int64(2), DuePeriods(a12Boss, a12Emp))

	uassert.Equal(t, int64(2_000_000), accrueAs(cur, a12Stranger, a12Boss, a12Emp))
	releaseAs(cur, a12Stranger, a12Boss, a12Emp)
	uassert.False(t, HasPosition(a12Boss, a12Emp), "known limit, unchanged from v1: the record is gone")
	uassert.Equal(t, 0, RosterOf(a12Boss))

	uassert.Equal(t, int64(1_980_000), BalanceOf(a12Emp), "the settled pay stayed with the employee")
	uassert.Equal(t, int64(1_980_000), claimAs(cur, a12Emp))

	drain(cur, a12Boss, a12Emp)
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}
