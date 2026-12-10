package payroll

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
	boss1 = testutils.TestAddress("prboss1")
	boss2 = testutils.TestAddress("prboss2")
	emp1  = testutils.TestAddress("premp1")
	emp2  = testutils.TestAddress("premp2")
	rando = testutils.TestAddress("prrando")

	// boss3/emp3 exist only for TestDueAmountRefusesOverflow, which
	// deliberately leaves an unsettleable position open. Nothing else
	// asserts anything about them — see that test's comment.
	boss3 = testutils.TestAddress("prboss3")
	emp3  = testutils.TestAddress("premp3")

	// boss4/emp4 and boss5/emp5 belong to the two unbounded-perPeriod
	// tests, which each strand a position deliberately and so must not
	// share a roster with anything that counts slots.
	boss4 = testutils.TestAddress("prboss4")
	emp4  = testutils.TestAddress("premp4")
	boss5 = testutils.TestAddress("prboss5")
	emp5  = testutils.TestAddress("premp5")
)

// HARNESS NOTES. Carried from the budgets, crowdfund and treasury_board
// suites — measured there, relied on here:
//
//   - testing.SetRealm records the override per FRAME INDEX: stage the
//     caller INLINE in this test function's own frame before a uassert
//     call, or inside a helper that stages and calls in one frame of its
//     own. Never inside a uassert closure — that staging does not take.
//
//   - testing.SkipHeights REPLACES the whole context (OriginCaller,
//     CurrentRealm, OriginSend included). Re-stage after every skip.
//     This suite skips constantly, so that is the single most common way
//     to write a test here that asserts the harness instead of the realm.
//
//   - Realm globals PERSIST across tests while banker state resets per
//     test. begin() disarms any leftover envelope and re-seeds the realm's
//     bank to its carried liabilities, so solvency is asserted in DELTA
//     form and every test tidies up after itself.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain the whole transaction reverts. Every abort asserted
//     below happens strictly BEFORE this realm writes state, and the one
//     case where the untouched state IS the point
//     (TestAccrueRefusalConsumesNothing) asserts it directly rather than
//     relying on a rollback that does not happen in this harness.
//
//   - The SEND envelope is process-global: a staged envelope must be
//     cleared (SetOriginSend(nil)) before the next non-payable call, or
//     rejectStraySend fires and the test asserts the harness leak instead
//     of the guard.
//
// unsafe.CurrentRealm() is not available to a unit test, so `self` is
// seeded from the package path the same way the chain derives it.
func init() {
	self = chain.PackageAddress(
		"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/payroll/v2")
}

type baseline struct {
	held   int64
	pooled int64
	credit int64
	fees   int64
}

func begin() baseline {
	testing.SetOriginSend(nil)
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{
		held:   Held(),
		pooled: TotalPooled(),
		credit: AccruedTotal(),
		fees:   FeesAccrued(),
	}
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// assertSolvent asserts the two things about the monetary invariant that
// can actually FAIL: that the realm never owes more than it holds, and
// that Liabilities() decomposes exactly into pooled coins plus employee
// credit plus the fee pot. Neither follows from any definition in
// payroll.gno.
//
// What it does NOT assert is Held() == Liabilities() + Surplus(), because
// Surplus() is computed as Held()-Liabilities() and the equation is
// therefore a tautology dressed as a check.
//
// This comment wrote the invariant as `H == P + L + S` until the
// pre-deploy audit. That form double-counts P, because Liabilities()
// already contains TotalPooled() — the assertions below always had it
// right, and the three prose copies of it (here, TestMonetaryInvariant,
// and payroll.gno's package doc) were all wrong in the same direction.
//
// It also re-derives the P term the slow way, from the employers tree, and
// cross-checks the roster counter against the positions actually stored.
// Both are maintained incrementally, which is exactly the shape that
// drifts silently.
func assertSolvent(t *testing.T) {
	uassert.True(t, Held() >= Liabilities())
	uassert.Equal(t, TotalPooled()+AccruedTotal()+FeesAccrued(), Liabilities())

	sum := int64(0)
	rosters := map[string]int{}
	employers.Iterate("", "", func(k string, v any) bool {
		e := v.(*employer)
		uassert.True(t, e.pool >= 0)
		uassert.True(t, e.roster >= 0)
		sum += e.pool
		rosters[k] = e.roster
		return false
	})
	uassert.Equal(t, sum, TotalPooled())

	counted := map[string]int{}
	n := 0
	positions.Iterate("", "", func(k string, v any) bool {
		p := v.(*position)
		uassert.Equal(t, k, posKey(p.employer, p.employee))
		counted[p.employer.String()]++
		n++
		return false
	})
	uassert.Equal(t, n, OpenPositions())
	for k, want := range counted {
		uassert.Equal(t, want, rosters[k])
	}
}

// --- call helpers: one frame each, staging and calling together ---

func fundAs(cur realm, from address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	n := Fund(cross(cur))
	testing.SetOriginSend(nil)
	return n
}

func hireAs(cur realm, from, employee address, perPeriod, periodBlocks, start, end int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Hire(cross(cur), employee, perPeriod, periodBlocks, start, end)
}

func accrueAs(cur realm, from, employer, employee address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Accrue(cross(cur), employer, employee)
}

func terminateAs(cur realm, from, employee address) {
	testing.SetRealm(testing.NewUserRealm(from))
	Terminate(cross(cur), employee)
}

func releaseAs(cur realm, from, employer, employee address) {
	testing.SetRealm(testing.NewUserRealm(from))
	Release(cross(cur), employer, employee)
}

func claimAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Claim(cross(cur))
}

func withdrawPoolAs(cur realm, from address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawPool(cross(cur), amount)
}

func withdrawAllAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawPoolAll(cross(cur))
}

func withdrawFeesAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawFees(cross(cur))
}

func balanceOf(addr address) int64 { return coinio.HeldAt(addr, Denom) }

// hireNow opens a position starting at the current height, which is the
// shape almost every test wants. Hire refuses a past start, so "now" is
// the earliest legal start and the first period closes one period later.
func hireNow(cur realm, from, employee address, perPeriod, periodBlocks int64) int64 {
	start := Height()
	hireAs(cur, from, employee, perPeriod, periodBlocks, start, OpenEnded)
	return start
}

// --- the pool ---

func TestFundMakesAnEmployer(cur realm, t *testing.T) {
	b := begin()
	uassert.Equal(t, int64(0), PoolOf(boss1))

	pool := fundAs(cur, boss1, MinFunding)
	uassert.Equal(t, MinFunding, pool)
	uassert.Equal(t, MinFunding, PoolOf(boss1))
	uassert.Equal(t, b.pooled+MinFunding, TotalPooled())
	uassert.Equal(t, 0, RosterOf(boss1))
	assertSolvent(t)

	// The withdrawal moves COINS, not only the counter. Asserting the
	// counter alone would pass against a realm that debits the pool and
	// never pays out, which is the shape that turns a user's balance into
	// sweepable surplus.
	before := balanceOf(boss1)
	uassert.Equal(t, int64(0), withdrawAllAs(cur, boss1))
	uassert.Equal(t, before+MinFunding, balanceOf(boss1))
	uassert.Equal(t, int64(0), PoolOf(boss1))
	assertSolvent(t)
}

func TestFundBelowMinimumAborts(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(boss1))
	testing.SetOriginSend(ugnot(MinFunding - 1))
	testing.IssueCoins(Address(), ugnot(MinFunding-1))
	uassert.AbortsWithMessage(t, cur, "funding is below MinFunding",
		func() { Fund(cross(cur)) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), PoolOf(boss1))
}

func TestWithdrawPoolAllOnEmptyAborts(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "unknown employer",
		func() { WithdrawPoolAll(cross(cur)) })
}

// TestWithdrawPoolAllOnEmptyPoolAborts is a DIFFERENT case from the test
// above, and the difference is the whole reason it exists: there the address
// has no employer record at all and the refusal comes from mustEmployer one
// step earlier, so that test cannot see WithdrawPoolAll's own empty-pool
// guard. An employer record survives its pool going to zero.
func TestWithdrawPoolAllOnEmptyPoolAborts(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)
	withdrawAllAs(cur, boss1)
	uassert.Equal(t, int64(0), PoolOf(boss1))

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "no pool to withdraw",
		func() { WithdrawPoolAll(cross(cur)) })
	assertSolvent(t)
}

func TestWithdrawPoolRefusesNonPositive(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "amount must be positive",
		func() { WithdrawPool(cross(cur), 0) })
	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "amount must be positive",
		func() { WithdrawPool(cross(cur), -1) })

	uassert.Equal(t, MinFunding, PoolOf(boss1))
	withdrawAllAs(cur, boss1)
	assertSolvent(t)
}

// TestWithdrawPoolBeyondPoolAborts pins the bound that keeps pools from
// being fungible with each other. The counter is per-employer; the coins are
// one balance, so without this check an employer could withdraw coins
// backing another employer's pool or an employee's accrued balance.
func TestWithdrawPoolBeyondPoolAborts(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)
	fundAs(cur, boss2, MinFunding)

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "amount exceeds pool",
		func() { WithdrawPool(cross(cur), MinFunding+1) })

	uassert.Equal(t, MinFunding, PoolOf(boss1))
	uassert.Equal(t, MinFunding, PoolOf(boss2))
	withdrawAllAs(cur, boss1)
	withdrawAllAs(cur, boss2)
	assertSolvent(t)
}

func TestStraySendIsRefused(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)

	// A non-payable entrypoint with coins attached. Staged inline, in this
	// frame, per the harness note.
	testing.SetRealm(testing.NewUserRealm(boss1))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { WithdrawPool(cross(cur), 1) })
	testing.SetOriginSend(nil)

	uassert.Equal(t, MinFunding, PoolOf(boss1))
	withdrawAllAs(cur, boss1)
}

// --- the accrual property: THE reason this realm exists ---

// TestUnclaimedPeriodsAccumulate is the differentiating test. budgets'
// equivalent asserts the OPPOSITE for a spending authority: an unused
// window there is gone, because a budget is permission and not debt. Here
// an employee who collects nothing for three periods is owed three.
//
// If this assertion is ever "fixed" to expect one period, the realm has
// become a refilling allowance and payroll has no reason to exist beside
// budgets.
func TestUnclaimedPeriodsAccumulate(cur realm, t *testing.T) {
	b := begin()
	const salary = int64(100_000)
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, salary, MinPeriodBlocks)

	// Nothing at the start: salary is paid in arrears.
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))

	// Three whole periods elapse with no Accrue in between.
	testing.SkipHeights(3 * MinPeriodBlocks)
	uassert.Equal(t, int64(3), DuePeriods(boss1, emp1))
	uassert.Equal(t, 3*salary, DueAmount(boss1, emp1))

	// One call settles all three — accrual, not a refill.
	gross := accrueAs(cur, rando, boss1, emp1)
	uassert.Equal(t, 3*salary, gross)
	uassert.Equal(t, int64(3), PaidPeriodsOf(boss1, emp1))
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))

	// 1% fee, floored in the employee's favour.
	fee := 3 * salary / 100
	uassert.Equal(t, 3*salary-fee, BalanceOf(emp1))
	uassert.Equal(t, b.fees+fee, FeesAccrued())
	assertSolvent(t)

	cleanup(cur, boss1, emp1)
}

// TestPartialPeriodIsNotPaid pins the arrears rule at the boundary: one
// block short of a period closing, nothing is due; at the exact closing
// height, one period is.
func TestPartialPeriodIsNotPaid(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	testing.SkipHeights(MinPeriodBlocks - 1)
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))

	testing.SkipHeights(1)
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))

	accrueAs(cur, rando, boss1, emp1)
	assertSolvent(t)
	cleanup(cur, boss1, emp1)
}

func TestAccrueWithNothingDueAborts(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "no periods are due",
		func() { Accrue(cross(cur), boss1, emp1) })

	cleanupUnstarted(cur, boss1, emp1)
}

// --- solvency: the pool bounds HOW MANY periods clear, never WHETHER ---

func TestPoolBoundsPeriodsNotAmounts(cur realm, t *testing.T) {
	begin()
	const salary = int64(400_000)
	fundAs(cur, boss1, MinFunding) // 1_000_000: covers two periods, not three
	hireNow(cur, boss1, emp1, salary, MinPeriodBlocks)

	testing.SkipHeights(3 * MinPeriodBlocks)
	uassert.Equal(t, int64(3), DuePeriods(boss1, emp1))
	uassert.Equal(t, 3*salary, DueAmount(boss1, emp1))
	// The honest number, and it is less than DueAmount without anything
	// being wrong. The difference is exactly the shortfall.
	uassert.Equal(t, 2*salary, AccruableAmount(boss1, emp1))

	gross := accrueAs(cur, rando, boss1, emp1)
	uassert.Equal(t, 2*salary, gross)

	// Two settled IN FULL, the third still due. Not three part-paid, and no
	// capacity burned.
	uassert.Equal(t, int64(2), PaidPeriodsOf(boss1, emp1))
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))
	uassert.Equal(t, MinFunding-2*salary, PoolOf(boss1))
	assertSolvent(t)

	// Refunding the pool makes the third period payable, unchanged.
	fundAs(cur, boss1, MinFunding)
	uassert.Equal(t, salary, accrueAs(cur, rando, boss1, emp1))
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))
	assertSolvent(t)

	cleanup(cur, boss1, emp1)
}

// TestAccrueRefusalConsumesNothing is the case where untouched state IS
// the point, so it is asserted directly rather than through a rollback the
// harness does not perform.
func TestAccrueRefusalConsumesNothing(cur realm, t *testing.T) {
	begin()
	const salary = int64(500_000)
	fundAs(cur, boss1, MinFunding)
	hireNow(cur, boss1, emp1, salary, MinPeriodBlocks)
	testing.SkipHeights(MinPeriodBlocks)

	// Drain the pool below one period, then try to accrue.
	withdrawPoolAs(cur, boss1, MinFunding-1)
	uassert.Equal(t, int64(1), PoolOf(boss1))
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))
	uassert.Equal(t, int64(0), AccruableAmount(boss1, emp1))

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "employer's pool cannot cover one period",
		func() { Accrue(cross(cur), boss1, emp1) })

	// Nothing moved, and the period is STILL due — the refusal did not
	// consume it.
	uassert.Equal(t, int64(1), PoolOf(boss1))
	uassert.Equal(t, int64(0), PaidPeriodsOf(boss1, emp1))
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))
	assertSolvent(t)

	// Refund and settle, so the suite leaves nothing behind.
	fundAs(cur, boss1, MinFunding)
	accrueAs(cur, rando, boss1, emp1)
	cleanup(cur, boss1, emp1)
}

// --- the canonical-address guard ---

// TestHireRefusesUppercaseEmployee measures the PREMISE of Hire's
// lowercase clause rather than asserting it from the bech32 spec. If
// IsValid() ever stops accepting the uppercase spelling, the first
// assertion fails and the clause's comment must be corrected — which is
// the point of measuring it.
//
// The stake here is higher than in budgets' equivalent: an uppercase
// position would accrue real coins into a ledger key no Claim can produce.
func TestHireRefusesUppercaseEmployee(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)

	upper := address(strings.ToUpper(string(emp1)))
	uassert.True(t, upper != emp1)
	uassert.True(t, upper.IsValid()) // the hazard, measured on this toolchain

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur,
		"employee is not a valid address in canonical (lowercase) form",
		func() { Hire(cross(cur), upper, 100_000, MinPeriodBlocks, Height(), OpenEnded) })

	// The other half of the same clause, and it needs its own case: an
	// address that is already lowercase passes the canonical test, so only
	// IsValid() can refuse it. A sabotage that drops IsValid() is invisible
	// to the uppercase case above.
	bogus := address("g1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	uassert.False(t, bogus.IsValid())
	uassert.Equal(t, string(bogus), strings.ToLower(string(bogus)))

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur,
		"employee is not a valid address in canonical (lowercase) form",
		func() { Hire(cross(cur), bogus, 100_000, MinPeriodBlocks, Height(), OpenEnded) })

	uassert.Equal(t, 0, RosterOf(boss1))
	uassert.False(t, HasPosition(boss1, upper))
	uassert.False(t, HasPosition(boss1, bogus))
	withdrawAllAs(cur, boss1)
	assertSolvent(t)
}

// --- Hire validation ---

func TestHireRequiresAFundedPool(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "unknown employer",
		func() { Hire(cross(cur), emp1, 100_000, MinPeriodBlocks, Height(), OpenEnded) })
}

func TestHireRefusesBackdatedStart(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)
	testing.SkipHeights(10)

	// A backdated start would make many periods due in the same
	// transaction that opened the position — a hire that behaves like a
	// withdrawal. Re-stage after the skip, per the harness note.
	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "startHeight is in the past",
		func() { Hire(cross(cur), emp1, 100_000, MinPeriodBlocks, Height()-1, OpenEnded) })

	uassert.Equal(t, 0, RosterOf(boss1))
	withdrawAllAs(cur, boss1)
}

func TestHireRefusesDegenerateTerms(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "perPeriod is below MinPerPeriod",
		func() { Hire(cross(cur), emp1, MinPerPeriod-1, MinPeriodBlocks, Height(), OpenEnded) })

	// periodBlocks of 0 is refused here even though budgets accepts a
	// period of 0 as "one lifetime window": a salary has no such reading,
	// and duePeriods would divide by it.
	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "periodBlocks is below MinPeriodBlocks",
		func() { Hire(cross(cur), emp1, 100_000, 0, Height(), OpenEnded) })

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "position ends before its first period completes",
		func() {
			Hire(cross(cur), emp1, 100_000, MinPeriodBlocks,
				Height(), Height()+MinPeriodBlocks-1)
		})

	// An endHeight at or before startHeight has its own refusal, and it
	// needs its own case: the first-period check above SUBSUMES it
	// numerically (a non-positive term is always shorter than one period),
	// so only the MESSAGE distinguishes the two guards. Asserting the
	// message is what keeps the earlier check from being silently
	// redundant.
	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "endHeight must be after startHeight, or OpenEnded",
		func() { Hire(cross(cur), emp1, 100_000, MinPeriodBlocks, Height(), Height()) })

	uassert.Equal(t, 0, RosterOf(boss1))
	withdrawAllAs(cur, boss1)
}

// TestHireRefusesAnEmptiedPool reaches Hire's own pool check, which
// TestHireRequiresAFundedPool cannot: there the caller has no employer
// record and mustEmployer refuses one step earlier.
func TestHireRefusesAnEmptiedPool(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)
	withdrawAllAs(cur, boss1)
	uassert.Equal(t, int64(0), PoolOf(boss1))

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "fund a pool before hiring",
		func() { Hire(cross(cur), emp1, 100_000, MinPeriodBlocks, Height(), OpenEnded) })

	uassert.Equal(t, 0, RosterOf(boss1))
	uassert.False(t, HasPosition(boss1, emp1))
	assertSolvent(t)
}

// TestHireFillsTheRosterBound exercises MaxRoster, this realm's one
// availability bound. The bound is per-employer by construction, so filling
// it is self-harm rather than a griefing vector — and that is asserted here
// rather than argued, by hiring under a second employer once the first is
// full.
func TestHireFillsTheRosterBound(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)

	staff := make([]address, 0, MaxRoster)
	for i := 0; i < MaxRoster; i++ {
		who := testutils.TestAddress("prbulk" + strconv.Itoa(i))
		staff = append(staff, who)
		hireAs(cur, boss1, who, MinPerPeriod, MinPeriodBlocks, Height(), OpenEnded)
	}
	uassert.Equal(t, MaxRoster, RosterOf(boss1))
	uassert.Equal(t, MaxRoster, len(staff))

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "employer roster is full",
		func() { Hire(cross(cur), emp1, MinPerPeriod, MinPeriodBlocks, Height(), OpenEnded) })

	// A full roster belongs to its employer alone.
	fundAs(cur, boss2, MinFunding)
	hireNow(cur, boss2, emp1, MinPerPeriod, MinPeriodBlocks)
	uassert.Equal(t, 1, RosterOf(boss2))
	assertSolvent(t)

	for _, who := range staff {
		cleanupUnstarted(cur, boss1, who)
	}
	uassert.Equal(t, 0, RosterOf(boss1))
	cleanupUnstarted(cur, boss2, emp1)
	assertSolvent(t)
}

func TestDuplicateHireAborts(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, MinFunding)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur,
		"this employee already has an open position with this employer",
		func() { Hire(cross(cur), emp1, 100_000, MinPeriodBlocks, Height(), OpenEnded) })

	uassert.Equal(t, 1, RosterOf(boss1))
	cleanupUnstarted(cur, boss1, emp1)
}

// TestTwoEmployersOneEmployee pins the global-ledger decision: an employee
// paid by two employers has ONE balance and ONE Claim, while the positions
// stay independent.
func TestTwoEmployersOneEmployee(cur realm, t *testing.T) {
	begin()
	const a, bAmt = int64(100_000), int64(250_000)
	fundAs(cur, boss1, 1_000_000)
	fundAs(cur, boss2, 1_000_000)
	hireNow(cur, boss1, emp1, a, MinPeriodBlocks)
	hireNow(cur, boss2, emp1, bAmt, MinPeriodBlocks)

	testing.SkipHeights(MinPeriodBlocks)
	accrueAs(cur, rando, boss1, emp1)
	accrueAs(cur, rando, boss2, emp1)

	gross := a + bAmt
	want := (a - a/100) + (bAmt - bAmt/100)
	uassert.Equal(t, want, BalanceOf(emp1))
	uassert.Equal(t, 1, RosterOf(boss1))
	uassert.Equal(t, 1, RosterOf(boss2))
	uassert.True(t, gross > want)
	assertSolvent(t)

	// One Claim empties both employers' contributions at once.
	before := balanceOf(emp1)
	paid := claimAs(cur, emp1)
	uassert.Equal(t, want, paid)
	uassert.Equal(t, before+want, balanceOf(emp1))
	uassert.Equal(t, int64(0), BalanceOf(emp1))
	assertSolvent(t)

	cleanup(cur, boss1, emp1)
	cleanup(cur, boss2, emp1)
}

// --- termination: two steps, and why ---

// TestTerminateStopsTheClockAndKeepsTheDebt is the employee's protection.
// Collapsing Terminate and Release into one call would destroy the two
// periods still owed here.
func TestTerminateStopsTheClockAndKeepsTheDebt(cur realm, t *testing.T) {
	begin()
	const salary = int64(100_000)
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, salary, MinPeriodBlocks)

	testing.SkipHeights(2 * MinPeriodBlocks)
	terminateAs(cur, boss1, emp1)
	uassert.Equal(t, int64(2), DuePeriods(boss1, emp1))

	// The clock really stopped: far more time passes and nothing is added.
	testing.SkipHeights(50 * MinPeriodBlocks)
	uassert.Equal(t, int64(2), DuePeriods(boss1, emp1))

	// And the debt is still accruable, by anyone.
	uassert.Equal(t, 2*salary, accrueAs(cur, rando, boss1, emp1))
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))
	assertSolvent(t)

	releaseAs(cur, rando, boss1, emp1)
	uassert.False(t, HasPosition(boss1, emp1))
	uassert.Equal(t, 0, RosterOf(boss1))
	drain(cur, boss1, emp1)
}

// TestTerminateRefusesAnEndedPosition is not a tidiness check. Terminate
// sets endHeight to NOW, so applying it to a position whose term already
// expired would move the end height FORWARD — resurrecting a closed
// position and making further periods due against a term the employer had
// already ended.
func TestTerminateRefusesAnEndedPosition(cur realm, t *testing.T) {
	begin()
	const salary = int64(100_000)
	fundAs(cur, boss1, 1_000_000)

	start := Height()
	hireAs(cur, boss1, emp1, salary, MinPeriodBlocks, start, start+MinPeriodBlocks)

	testing.SkipHeights(3 * MinPeriodBlocks)
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))

	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "position has already ended",
		func() { Terminate(cross(cur), emp1) })

	uassert.Equal(t, start+MinPeriodBlocks, EndHeightOf(boss1, emp1))
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))

	accrueAs(cur, rando, boss1, emp1)
	releaseAs(cur, rando, boss1, emp1)
	drain(cur, boss1, emp1)
	assertSolvent(t)
}

func TestReleaseRefusesWhileAnythingIsDue(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)
	testing.SkipHeights(2 * MinPeriodBlocks)
	terminateAs(cur, boss1, emp1)

	// This is what makes a permissionless Release safe: a stranger cannot
	// destroy an unpaid obligation.
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "position has unsettled periods",
		func() { Release(cross(cur), boss1, emp1) })
	uassert.True(t, HasPosition(boss1, emp1))

	accrueAs(cur, rando, boss1, emp1)
	releaseAs(cur, rando, boss1, emp1)
	uassert.False(t, HasPosition(boss1, emp1))
	drain(cur, boss1, emp1)
}

func TestReleaseRefusesAnOpenEndedPosition(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "position has not ended",
		func() { Release(cross(cur), boss1, emp1) })

	cleanupUnstarted(cur, boss1, emp1)
}

func TestOnlyTheEmployerTerminates(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	// mustPosition keys on the CALLER as employer, so a stranger's
	// Terminate cannot find the position at all — the guard is structural
	// rather than a separate ownership check.
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "unknown position",
		func() { Terminate(cross(cur), emp1) })

	testing.SetRealm(testing.NewUserRealm(emp1))
	uassert.AbortsWithMessage(t, cur, "unknown position",
		func() { Terminate(cross(cur), emp1) })

	uassert.Equal(t, OpenEnded, EndHeightOf(boss1, emp1))
	cleanupUnstarted(cur, boss1, emp1)
}

// TestFixedTermStopsAtEndHeight checks the endHeight horizon independently
// of Terminate: a position with a declared end accrues exactly its term.
func TestFixedTermStopsAtEndHeight(cur realm, t *testing.T) {
	begin()
	const salary = int64(100_000)
	fundAs(cur, boss1, 1_000_000)

	start := Height()
	hireAs(cur, boss1, emp1, salary, MinPeriodBlocks, start, start+2*MinPeriodBlocks)

	testing.SkipHeights(10 * MinPeriodBlocks)
	uassert.Equal(t, int64(2), DuePeriods(boss1, emp1))
	uassert.Equal(t, 2*salary, accrueAs(cur, rando, boss1, emp1))

	releaseAs(cur, rando, boss1, emp1)
	drain(cur, boss1, emp1)
}

// TestFutureStartAccruesNothingYet pins the other end of the horizon.
func TestFutureStartAccruesNothingYet(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)

	start := Height() + 5*MinPeriodBlocks
	hireAs(cur, boss1, emp1, 100_000, MinPeriodBlocks, start, OpenEnded)

	testing.SkipHeights(5 * MinPeriodBlocks)
	uassert.Equal(t, int64(0), DuePeriods(boss1, emp1))

	testing.SkipHeights(MinPeriodBlocks)
	uassert.Equal(t, int64(1), DuePeriods(boss1, emp1))

	accrueAs(cur, rando, boss1, emp1)
	cleanup(cur, boss1, emp1)
}

// --- claiming ---

func TestClaimIsTheEmployeeOnly(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)
	testing.SkipHeights(MinPeriodBlocks)
	accrueAs(cur, rando, boss1, emp1)
	uassert.True(t, BalanceOf(emp1) > 0)

	// There is no claim-on-behalf-of: a third party must not choose the
	// moment someone else's coins move. A stranger has no balance, so the
	// refusal is the no-balance abort rather than an ownership check.
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "no balance to claim",
		func() { Claim(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(boss1))
	uassert.AbortsWithMessage(t, cur, "no balance to claim",
		func() { Claim(cross(cur)) })

	uassert.True(t, BalanceOf(emp1) > 0)
	claimAs(cur, emp1)
	uassert.Equal(t, int64(0), BalanceOf(emp1))
	assertSolvent(t)
	cleanup(cur, boss1, emp1)
}

func TestFeesGoOnlyToTheCollector(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)
	testing.SkipHeights(MinPeriodBlocks)
	accrueAs(cur, rando, boss1, emp1)

	fees := FeesAccrued()
	uassert.True(t, fees > 0)
	before := balanceOf(FeeCollector)

	// Anyone may call it; the destination is a compile-time constant, so a
	// stranger calling it cannot influence where the coins go.
	paid := withdrawFeesAs(cur, rando)
	uassert.Equal(t, fees, paid)
	uassert.Equal(t, before+fees, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), FeesAccrued())
	assertSolvent(t)

	cleanup(cur, boss1, emp1)
}

// TestWithdrawFeesWithNoFeesAborts keeps WithdrawFees from reporting success
// over a zero transfer. Realm globals persist across tests in this harness,
// so the pot is emptied first rather than assumed empty.
func TestWithdrawFeesWithNoFeesAborts(cur realm, t *testing.T) {
	begin()
	if FeesAccrued() > 0 {
		withdrawFeesAs(cur, rando)
	}
	uassert.Equal(t, int64(0), FeesAccrued())

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsWithMessage(t, cur, "no fees accrued",
		func() { WithdrawFees(cross(cur)) })
	assertSolvent(t)
}

// --- the monetary invariant ---

// TestMonetaryInvariant walks a full lifecycle and asserts the monetary
// invariant in the only form that can fail, after every single step:
// Liabilities() == TotalPooled() + AccruedTotal() + FeesAccrued(), beside
// Held() >= Liabilities(). The other half, Held() == Liabilities() +
// Surplus(), is definitional — Surplus() is computed as
// Held()-Liabilities() — so asserting it would be a tautology.
//
// This comment said `Held() == TotalPooled() + Liabilities() + Surplus()`
// until the pre-deploy audit. That double-counts the pools, because
// Liabilities() already contains TotalPooled(); assertSolvent always
// encoded the correct decomposition, so only the prose was wrong. The
// same error sat in payroll.gno's package doc, where addpkg would have
// frozen it.
func TestMonetaryInvariant(cur realm, t *testing.T) {
	begin()
	assertSolvent(t)

	fundAs(cur, boss1, 1_000_000)
	assertSolvent(t)
	fundAs(cur, boss2, 1_000_000)
	assertSolvent(t)

	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)
	assertSolvent(t)
	hireNow(cur, boss1, emp2, 250_000, 2*MinPeriodBlocks)
	assertSolvent(t)
	hireNow(cur, boss2, emp2, 50_000, MinPeriodBlocks)
	assertSolvent(t)

	testing.SkipHeights(3 * MinPeriodBlocks)
	accrueAs(cur, rando, boss1, emp1)
	assertSolvent(t)
	accrueAs(cur, rando, boss1, emp2)
	assertSolvent(t)
	accrueAs(cur, rando, boss2, emp2)
	assertSolvent(t)

	claimAs(cur, emp1)
	assertSolvent(t)
	withdrawFeesAs(cur, rando)
	assertSolvent(t)

	terminateAs(cur, boss1, emp1)
	assertSolvent(t)
	releaseAs(cur, rando, boss1, emp1)
	assertSolvent(t)

	withdrawPoolAs(cur, boss1, 1)
	assertSolvent(t)

	// Tidy up: settle and remove everything this test opened.
	cleanup(cur, boss1, emp2)
	cleanup(cur, boss2, emp2)
	drain(cur, boss1, emp1)
	drain(cur, boss2, emp1)
	claimIfAny(cur, emp2)
	assertSolvent(t)
}

// TestSurplusIsSweepable pins the surplus term with coins that never came
// through an entrypoint.
func TestSurplusIsSweepable(cur realm, t *testing.T) {
	begin()
	uassert.Equal(t, int64(0), Surplus())

	// A push that bypasses every entrypoint, which is exactly what
	// Surplus() is for.
	testing.IssueCoins(Address(), ugnot(777))
	uassert.Equal(t, int64(777), Surplus())
	uassert.True(t, Held() > Liabilities())
	assertSolvent(t)

	before := balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(rando))
	swept := SweepSurplus(cross(cur))
	uassert.Equal(t, int64(777), swept)
	uassert.Equal(t, before+777, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), Surplus())
	assertSolvent(t)

	// Everything above runs with the realm owing NOTHING, and that makes it
	// blind to the liability term in both places it appears: with l == 0,
	// `h - l` is indistinguishable from `h`, and a reserve of Liabilities()
	// is indistinguishable from a reserve of 0. Measured, not reasoned —
	// the mutation sweep reported both of those sabotages UNCAUGHT against
	// the assertions above. A pool has to be in the way.
	// Relative, not absolute: realm globals persist across tests in this
	// harness, so an earlier test's leftover pool would break an absolute
	// figure here and that failure would say nothing about the sabotage
	// this block exists to catch.
	liab0, pool0 := Liabilities(), PoolOf(boss1)
	fundAs(cur, boss1, MinFunding)
	testing.IssueCoins(Address(), ugnot(555))
	uassert.Equal(t, liab0+MinFunding, Liabilities())
	uassert.True(t, Liabilities() > 0)
	uassert.Equal(t, int64(555), Surplus())

	before = balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(rando))
	swept = SweepSurplus(cross(cur))
	uassert.Equal(t, int64(555), swept)
	uassert.Equal(t, before+555, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), Surplus())

	// The pool is still THERE, not merely still counted. A sweep that
	// reserved nothing would leave the counter at MinFunding over a realm
	// that no longer holds the coins, and only the withdrawal shows it.
	uassert.Equal(t, pool0+MinFunding, PoolOf(boss1))
	bossBefore := balanceOf(boss1)
	uassert.Equal(t, int64(0), withdrawAllAs(cur, boss1))
	uassert.Equal(t, bossBefore+pool0+MinFunding, balanceOf(boss1))
	assertSolvent(t)
}

// --- duePeriods as a pure function ---

// TestDuePeriodsIsPure exercises the accrual arithmetic directly, with no
// chain, no coins and no harness staging. The realm's whole claim rests on
// this function, and here it is checked at its boundaries rather than
// through the entrypoints that call it.
func TestDuePeriodsIsPure(t *testing.T) {
	p := &position{
		perPeriod:    100,
		periodBlocks: 10,
		startHeight:  1000,
		endHeight:    OpenEnded,
	}

	// Arrears: nothing at the start, nothing mid-period, one at the close.
	uassert.Equal(t, int64(0), duePeriods(p, 1000))
	uassert.Equal(t, int64(0), duePeriods(p, 1009))
	uassert.Equal(t, int64(1), duePeriods(p, 1010))
	uassert.Equal(t, int64(1), duePeriods(p, 1019))
	uassert.Equal(t, int64(2), duePeriods(p, 1020))

	// Before the start height, including strictly before.
	uassert.Equal(t, int64(0), duePeriods(p, 999))
	uassert.Equal(t, int64(0), duePeriods(p, 0))

	// Accrual: unpaid periods accumulate without bound.
	uassert.Equal(t, int64(100), duePeriods(p, 2000))

	// paidPeriods subtracts, and never goes negative even if the counter
	// somehow ran ahead of the clock.
	p.paidPeriods = 2
	uassert.Equal(t, int64(98), duePeriods(p, 2000))
	p.paidPeriods = 100
	uassert.Equal(t, int64(0), duePeriods(p, 2000))
	p.paidPeriods = 200
	uassert.Equal(t, int64(0), duePeriods(p, 2000))

	// endHeight clamps the horizon, and clamping is independent of `now`.
	q := &position{perPeriod: 100, periodBlocks: 10, startHeight: 1000, endHeight: 1025}
	uassert.Equal(t, int64(2), duePeriods(q, 1025))
	uassert.Equal(t, int64(2), duePeriods(q, 99999))
	// The partial third period at the end is never paid — the arrears rule
	// applied honestly, not a rounding bug.
	uassert.Equal(t, int64(2), duePeriods(q, 1_000_000))
}

func TestCheckedAddRefusesOverflow(t *testing.T) {
	const maxI64 = int64(9223372036854775807)
	const minI64 = int64(-9223372036854775808)

	v, ok := checkedAdd(3, 7)
	uassert.True(t, ok)
	uassert.Equal(t, int64(10), v)

	v, ok = checkedAdd(maxI64, 0)
	uassert.True(t, ok)
	uassert.Equal(t, maxI64, v)

	_, ok = checkedAdd(maxI64, 1)
	uassert.False(t, ok)
	_, ok = checkedAdd(maxI64-1, 2)
	uassert.False(t, ok)
	_, ok = checkedAdd(minI64, -1)
	uassert.False(t, ok)
}

// TestDueAmountRefusesOverflow reaches the one arithmetic in this realm with
// no pool bound behind it. DueAmount answers what an unbounded pool WOULD
// owe, so two due periods at an astronomic salary wrap int64 — and a view
// that lies about a salary is worse than one that refuses.
//
// DueAmount is not a crossing function and the test lives in this package,
// so the panic never crosses a realm boundary: this is PanicsWithMessage,
// not AbortsWithMessage, and Aborts* would not catch it at all.
//
// It uses boss3/emp3 and LEAVES THE POSITION OPEN ON PURPOSE, which is
// stated rather than hidden. The position can never be settled (the pool
// cannot cover even one period) and therefore can never be Released — the
// documented consequence of this realm's over-authorization choice, here
// as a live artifact. No other test asserts anything about boss3's roster
// or emp3.
func TestDueAmountRefusesOverflow(cur realm, t *testing.T) {
	begin()
	const huge = int64(9223372036854775807)/2 + 1
	fundAs(cur, boss3, MinFunding)
	hireNow(cur, boss3, emp3, huge, MinPeriodBlocks)

	testing.SkipHeights(2 * MinPeriodBlocks)
	uassert.Equal(t, int64(2), DuePeriods(boss3, emp3))
	uassert.Equal(t, int64(0), AccruableAmount(boss3, emp3))

	uassert.PanicsWithMessage(t, cur,
		"due amount would overflow; read DuePeriods and PerPeriodOf instead",
		func() { DueAmount(boss3, emp3) })

	withdrawAllAs(cur, boss3)
	assertSolvent(t)
}

func TestCheckedMulRefusesOverflow(t *testing.T) {
	const maxI64 = int64(9223372036854775807)

	v, ok := checkedMul(3, 7)
	uassert.True(t, ok)
	uassert.Equal(t, int64(21), v)

	v, ok = checkedMul(0, maxI64)
	uassert.True(t, ok)
	uassert.Equal(t, int64(0), v)

	// b == 0 is a DIFFERENT case from a == 0 and only this one can see the
	// zero short-circuit at all. Without it the function reaches c/b, and
	// with b == 0 that is a division by zero; with a == 0 the division is
	// by a non-zero operand and happens to return the right answer, so the
	// a == 0 case above passes against a realm with no short-circuit.
	v, ok = checkedMul(maxI64, 0)
	uassert.True(t, ok)
	uassert.Equal(t, int64(0), v)

	_, ok = checkedMul(maxI64, 2)
	uassert.False(t, ok)

	_, ok = checkedMul(maxI64/2+1, 2)
	uassert.False(t, ok)
}

// --- render ---

func TestRenderDoesNotPanic(cur realm, t *testing.T) {
	begin()
	fundAs(cur, boss1, 1_000_000)
	hireNow(cur, boss1, emp1, 100_000, MinPeriodBlocks)

	root := Render("")
	uassert.True(t, strings.Contains(root, "# payroll"))
	uassert.True(t, strings.Contains(root, "An allowance refills; a salary accrues."))
	uassert.True(t, strings.Contains(root, "open positions"))

	roster := Render(boss1.String())
	uassert.True(t, strings.Contains(roster, "Roster of"))
	uassert.True(t, strings.Contains(roster, emp1.String()))

	// An unknown employer renders a message, not a panic and not an empty
	// table that reads like "no staff".
	missing := Render(rando.String())
	uassert.True(t, strings.Contains(missing, "No employer record"))

	// Untrusted path content is sanitized rather than concatenated raw.
	injected := Render("# pwned\n\n[x](javascript:alert(1))")
	uassert.False(t, strings.Contains(injected, "javascript:alert(1)"))

	// A roster is ONE employer's. The positions tree is keyed
	// employer|employee and iterated over that prefix; without the bound,
	// boss2's staff would be listed under boss1. Only a NEGATIVE assertion
	// can see that, which is why the second employer is hired here.
	fundAs(cur, boss2, MinFunding)
	hireNow(cur, boss2, emp2, 100_000, MinPeriodBlocks)
	roster = Render(boss1.String())
	uassert.True(t, strings.Contains(roster, emp1.String()))
	uassert.False(t, strings.Contains(roster, emp2.String()))

	cleanupUnstarted(cur, boss2, emp2)
	cleanupUnstarted(cur, boss1, emp1)
}

// --- suite tidiness helpers ---

// cleanup settles whatever is due, terminates, releases, and returns the
// employer's remaining pool, so realm globals do not leak into the next
// test. Realm globals persist across tests in this harness, so leaving a
// position behind would silently change a later test's baseline.
func cleanup(cur realm, boss, emp address) {
	if HasPosition(boss, emp) {
		if DuePeriods(boss, emp) > 0 && AccruableAmount(boss, emp) > 0 {
			accrueAs(cur, rando, boss, emp)
		}
		if EndHeightOf(boss, emp) == OpenEnded {
			terminateAs(cur, boss, emp)
		}
		if DuePeriods(boss, emp) == 0 {
			releaseAs(cur, rando, boss, emp)
		}
	}
	drain(cur, boss, emp)
}

// cleanupUnstarted removes a position that has accrued nothing.
func cleanupUnstarted(cur realm, boss, emp address) {
	if HasPosition(boss, emp) {
		if EndHeightOf(boss, emp) == OpenEnded {
			terminateAs(cur, boss, emp)
		}
		if DuePeriods(boss, emp) == 0 {
			releaseAs(cur, rando, boss, emp)
		}
	}
	drain(cur, boss, emp)
}

func drain(cur realm, boss, emp address) {
	if PoolOf(boss) > 0 {
		withdrawAllAs(cur, boss)
	}
	claimIfAny(cur, emp)
	if FeesAccrued() > 0 {
		withdrawFeesAs(cur, rando)
	}
}

func claimIfAny(cur realm, who address) {
	if BalanceOf(who) > 0 {
		claimAs(cur, who)
	}
}

// --- the unbounded perPeriod, both halves (audit Y1) ---

// Hire bounds perPeriod below with MinPerPeriod and NOT above. These two
// tests pin the consequence the package doc declares as a limitation, in
// both directions, because a declared limitation backed only by prose is
// a sentence and not a property.
//
// They are deliberately NOT written as "this is a bug". The position is
// unpayable only because its own employer chose the salary — owner comes
// from cur.Previous().Address() in Hire, never from a parameter, so no
// caller can strand a slot on somebody else's roster — and the employer's
// coins stay fully withdrawable throughout, which test A asserts rather
// than argues.

// unpayablePerPeriod is large enough that e.pool/perPeriod is 0 for any
// pool that could ever exist: the whole ugnot supply divided by this is
// still zero.
const unpayablePerPeriod = int64(1) << 62

// TestUnboundedPerPeriodStrandsTheSlotAfterOnePeriod is the permanence
// half. Once the first period completes there is no escape at all.
func TestUnboundedPerPeriodStrandsTheSlotAfterOnePeriod(cur realm, t *testing.T) {
	begin()

	fundAs(cur, boss4, MinFunding)
	hireNow(cur, boss4, emp4, unpayablePerPeriod, MinPeriodBlocks)
	uassert.Equal(t, 1, RosterOf(boss4))

	testing.SkipHeights(MinPeriodBlocks)
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, "employer's pool cannot cover one period",
		func() { accrueAs(cur, boss4, boss4, emp4) })

	// Funding a million GNOT does not help, and that is the point:
	// e.pool/perPeriod is integer division, so the shortfall is not a
	// matter of degree.
	fundAs(cur, boss4, 1_000_000_000_000)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "employer's pool cannot cover one period",
		func() { accrueAs(cur, boss4, boss4, emp4) })

	// Terminate stops the clock but settles nothing, so the completed
	// period stays due and Release refuses — now and at any later height.
	terminateAs(cur, boss4, emp4)
	uassert.AbortsWithMessage(t, cur, "position has unsettled periods",
		func() { releaseAs(cur, boss4, boss4, emp4) })
	testing.SkipHeights(100 * MinPeriodBlocks)
	uassert.AbortsWithMessage(t, cur, "position has unsettled periods",
		func() { releaseAs(cur, boss4, boss4, emp4) })

	// One MaxRoster slot is gone for good. The coins are not: the whole
	// pool comes back, which is what keeps this self-harm rather than
	// loss.
	uassert.Equal(t, 1, RosterOf(boss4))
	uassert.Equal(t, int64(0), withdrawAllAs(cur, boss4))
	uassert.Equal(t, int64(0), PoolOf(boss4))
}

// TestUnboundedPerPeriodIsRecoverableInsideTheFirstPeriod is the
// mitigation half — the one escape the package doc promises. If this test
// ever fails, that promise is false and the doc is immutable.
func TestUnboundedPerPeriodIsRecoverableInsideTheFirstPeriod(cur realm, t *testing.T) {
	begin()

	fundAs(cur, boss5, MinFunding)
	hireNow(cur, boss5, emp5, unpayablePerPeriod, MinPeriodBlocks)
	testing.SetOriginSend(nil)
	uassert.Equal(t, 1, RosterOf(boss5))

	// One block short of the first period, nothing is due yet.
	testing.SkipHeights(MinPeriodBlocks - 1)
	terminateAs(cur, boss5, emp5)
	releaseAs(cur, boss5, boss5, emp5)
	uassert.Equal(t, 0, RosterOf(boss5))

	withdrawAllAs(cur, boss5)
}
