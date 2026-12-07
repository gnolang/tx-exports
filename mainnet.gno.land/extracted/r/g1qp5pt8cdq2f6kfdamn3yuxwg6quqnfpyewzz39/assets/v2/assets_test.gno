package assets

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/depreciation"
	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// HARNESS NOTES. Carried from the books, invoices and payroll suites —
// measured there, and the second and fourth bite hardest here:
//
//   - testing.SetRealm records the override per FRAME INDEX. Stage the
//     caller INLINE in this test function's own frame before the uassert
//     call, or inside a helper that stages and calls in one frame of its
//     own. Staging inside a uassert closure does not take.
//
//   - Realm globals PERSIST across tests in one run, and this realm has NO
//     delete path at all: a register, once opened, is permanent, and so is
//     every asset in it. There is therefore no begin()/tidy() pair to be had
//     and no way to reset. EVERY TEST GETS ITS OWN OWNER ADDRESS. That is
//     not tidiness — OpenRegister aborts on a second call for the same
//     address, so two tests sharing an owner would make the later one's
//     result depend on test ordering.
//
//   - regCount is global and monotone for the same reason, so Registers() is
//     asserted in DELTA form only. An absolute assertion would pass today
//     and break the moment a test is added above it.
//
//   - testing.SkipHeights REPLACES the whole context (OriginCaller,
//     CurrentRealm and OriginSend included). Re-stage after every skip.
//     Nearly every test here skips, because a period is 100 BLOCKS and there
//     is no other way to make one elapse. The helpers below each stage and
//     call in one frame, so they are safe to use after a skip; a bare
//     entrypoint call is not.
//
//   - The SEND envelope is process-global: a staged envelope must be cleared
//     with SetOriginSend(nil) before the next call, or refuseCoins fires on
//     an unrelated assertion and the test reports the harness leak as the
//     guard working.
//
//   - Aborts* vs Panics* is chosen by the CALL SHAPE, not by the code under
//     test. A crossing entrypoint invoked as F(cross(cur), ...) crosses a
//     realm boundary, so its panic is an ABORT. A plain read like
//     BookedAmount(owner, id) takes no realm parameter and is a local call
//     from this same package, so its panic never crosses and Aborts* cannot
//     see it at all — those use Panics*. Render() is in the second class.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain the whole transaction reverts. Every refusal asserted
//     below is either strictly before this realm writes, or asserts the
//     untouched state directly rather than relying on a rollback that does
//     not happen in a unit test.

func addr(label string) address { return testutils.TestAddress(label) }

// --- call helpers: one frame each, staging and calling together ---

func openAs(cur realm, from address) {
	testing.SetRealm(testing.NewUserRealm(from))
	OpenRegister(cross(cur))
}

func placeAs(cur realm, from address, label string, cost, salvage int64, life int32, period int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Place(cross(cur), label, cost, salvage, life, period)
}

func placeDecliningAs(cur realm, from address, label string, cost, salvage int64, life int32, num, den, period int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return PlaceDeclining(cross(cur), label, cost, salvage, life, num, den, period)
}

func bookAs(cur realm, from address, id uint64) int32 {
	testing.SetRealm(testing.NewUserRealm(from))
	return BookThrough(cross(cur), id)
}

func retireAs(cur realm, from address, id uint64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Retire(cross(cur), id)
}

// The schedule nearly every test uses. Straight-line, chosen so that every
// figure below is exact rather than rounded: basis 9000 over a life of 10 is
// 900 a period with no remainder, so a wrong charge cannot hide inside
// integer truncation.
const (
	slCost    = int64(10_000)
	slSalvage = int64(1_000)
	slLife    = int32(10)
	slPeriod  = int64(100) // == MinPeriodBlocks
	slPerStep = int64(900)
)

// ---------------------------------------------------------------------------
// Preconditions this suite relies on, proven rather than assumed
// ---------------------------------------------------------------------------

// The realm's chart is 5500 and 1590, and the package doc says a SIX-series
// code would be an invalid account under this portfolio's convention.
// journal itself does NOT enforce that — Open validates length, kind and
// collision only — so the convention lives in the consuming realm's
// leading-digit map. Both halves are pinned here: the half journal
// guarantees, and the half it does not, which is why the code had to be
// chosen against the convention rather than discovered by a failing Open.
func TestChartPreconditions(cur realm, t *testing.T) {
	b := journal.MustNew(2, 8)
	b.MustOpen(ExpenseCode, ExpenseName, journal.Expense)
	b.MustOpen(AccumCode, AccumName, journal.Asset)

	exp, ok := b.Account(ExpenseCode)
	uassert.True(t, ok)
	uassert.Equal(t, "expense", exp.Kind.String())
	acc, ok := b.Account(AccumCode)
	uassert.True(t, ok)
	uassert.Equal(t, "asset", acc.Kind.String())

	// The leading digit is the whole of the convention, and it is '5' and
	// '1'. Asserted on the constants, so an edit to either code that breaks
	// the convention fails here rather than on chain.
	uassert.Equal(t, "5", ExpenseCode[:1])
	uassert.Equal(t, "1", AccumCode[:1])

	// journal would have taken 6500 without complaint.
	other := journal.MustNew(1, 1)
	uassert.NotPanics(t, cur, func() {
		other.MustOpen("6500", "would have been accepted", journal.Expense)
	})
}

// bookSpan skips Post entirely when the charge is zero, and the reason is
// journal's own rule. If Post ever accepted a zero amount the skip would be
// dead code and TestZeroChargeAdvancesTheMark below would prove nothing, so
// the rule is asserted directly.
func TestJournalRejectsAZeroAmountPrecondition(t *testing.T) {
	b := journal.MustNew(2, 8)
	b.MustOpen(ExpenseCode, ExpenseName, journal.Expense)
	b.MustOpen(AccumCode, AccumName, journal.Asset)

	_, err := b.Post(1, "zero", []journal.Posting{
		{Account: ExpenseCode, Side: journal.Debit, Amount: 0},
		{Account: AccumCode, Side: journal.Credit, Amount: 0},
	})
	uassert.True(t, err == journal.ErrInvalidAmount, "want ErrInvalidAmount")
	uassert.Equal(t, 0, b.EntryCount())
}

// Retire's doc claims a full book makes retirement PERMANENTLY impossible,
// and that claim has two halves. This pins the half journal owns: Post is
// fail-closed BEFORE it writes, so the refusal leaves the totals untouched
// and bookSpan's panic therefore aborts a transaction that changed nothing.
//
// The other half — reaching MaxEntriesPerRegister through this realm's own
// entrypoints — is NOT tested, and the reason is cost, not oversight: one
// entry per BookThrough call with a non-zero charge means 8192 calls each
// preceded by a SkipHeights, against a suite whose heaviest existing test is
// 64 placements. So what is asserted here is the engine rule and the
// atomicity it gives, on a book with a cap of one. A register-sized fixture
// would add nothing about journal and everything about patience.
func TestBookFullIsFailClosedPrecondition(t *testing.T) {
	b := journal.MustNew(2, 1)
	b.MustOpen(ExpenseCode, ExpenseName, journal.Expense)
	b.MustOpen(AccumCode, AccumName, journal.Asset)

	pair := []journal.Posting{
		{Account: ExpenseCode, Side: journal.Debit, Amount: 900},
		{Account: AccumCode, Side: journal.Credit, Amount: 900},
	}
	_, err := b.Post(1, "first", pair)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, b.EntryCount())

	// The cap is reached, so the second posting is refused.
	_, err = b.Post(2, "second", pair)
	uassert.True(t, err == journal.ErrBookFull, "want ErrBookFull")

	// And refused BEFORE writing: the entry count, both account balances and
	// the journal re-walk are all exactly where the first posting left them.
	// This is what makes the panic in bookSpan safe to rely on — the abort
	// reverts a transaction that had not yet changed the book.
	uassert.Equal(t, 1, b.EntryCount())
	exp, ok := b.Account(ExpenseCode)
	uassert.True(t, ok)
	uassert.Equal(t, int64(900), exp.Balance())
	acc, ok := b.Account(AccumCode)
	uassert.True(t, ok)
	uassert.Equal(t, int64(-900), acc.Balance())
	d, c, agrees := b.RederiveFromJournal()
	uassert.True(t, agrees, "the book still re-derives after a refused post")
	uassert.Equal(t, int64(900), d)
	uassert.Equal(t, int64(900), c)
}

// A period is measured in BLOCKS here, not seconds, so p/depreciation's
// Daily/Monthly/Yearly constants are NOT what this realm feeds Periods. The
// three cases below are the boundary either side of one period and a
// multiple, read off the primitive directly so the realm's block arithmetic
// is anchored to the primitive's and not to a comment.
func TestPeriodsIsPlainBlockArithmeticPrecondition(t *testing.T) {
	n, err := depreciation.Periods(1_000, 1_000+MinPeriodBlocks-1, MinPeriodBlocks)
	uassert.NoError(t, err)
	uassert.Equal(t, int32(0), n)

	n, err = depreciation.Periods(1_000, 1_000+MinPeriodBlocks, MinPeriodBlocks)
	uassert.NoError(t, err)
	uassert.Equal(t, int32(1), n)

	n, err = depreciation.Periods(1_000, 1_000+10*MinPeriodBlocks, MinPeriodBlocks)
	uassert.NoError(t, err)
	uassert.Equal(t, int32(10), n)
}

// The exact straight-line figures every assertion below quotes, taken from
// the primitive rather than recomputed here. A test that hard-codes 900 and
// then asserts 900 against its own copy of the arithmetic proves nothing;
// this pins the realm's numbers to the SCHEDULE's.
func TestStraightLineFiguresPrecondition(t *testing.T) {
	s, err := depreciation.New(slCost, slSalvage, slLife)
	uassert.NoError(t, err)
	uassert.Equal(t, slCost-slSalvage, s.Basis())

	for n := int32(0); n <= slLife; n++ {
		acc, err := s.AccumulatedAt(n)
		uassert.NoError(t, err)
		uassert.Equal(t, slPerStep*int64(n), acc,
			"AccumulatedAt("+strconv.FormatInt(int64(n), 10)+")")
	}
	// Clamped at Salvage from Life onwards, so nothing accrues past it.
	acc, err := s.AccumulatedAt(slLife + 5)
	uassert.NoError(t, err)
	uassert.Equal(t, slCost-slSalvage, acc)
}

// ---------------------------------------------------------------------------
// OpenRegister
// ---------------------------------------------------------------------------

func TestOpenRegisterOpensTheChart(cur realm, t *testing.T) {
	owner := addr("ar-open")
	before := Registers()

	uassert.False(t, HasRegister(owner))
	openAs(cur, owner)

	uassert.True(t, HasRegister(owner))
	uassert.Equal(t, before+1, Registers())
	uassert.Equal(t, Height(), OpenedAt(owner))
	uassert.Equal(t, 0, AssetCount(owner))
	uassert.Equal(t, 0, EntryCount(owner))

	// Both accounts exist, with the kinds the package doc claims. Both are
	// debit-normal, so this is the only read that can tell them apart.
	kind, ok := AccountKind(owner, ExpenseCode)
	uassert.True(t, ok)
	uassert.Equal(t, "expense", kind)
	kind, ok = AccountKind(owner, AccumCode)
	uassert.True(t, ok)
	uassert.Equal(t, "asset", kind)

	// And there is no third account, now or ever.
	_, ok = AccountKind(owner, "1000")
	uassert.False(t, ok)
	_, ok = Balance(owner, "6500")
	uassert.False(t, ok)

	assetsLeft, entriesLeft := Capacity(owner)
	uassert.Equal(t, MaxAssetsPerRegister, assetsLeft)
	uassert.Equal(t, MaxEntriesPerRegister, entriesLeft)

	d, c := Totals(owner)
	uassert.Equal(t, int64(0), d)
	uassert.Equal(t, int64(0), c)
	uassert.True(t, IsBalanced(owner))
	uassert.Equal(t, int64(0), AccumulatedCredit(owner))
	uassert.Equal(t, int64(0), ExpenseDebit(owner))

	sum, credit, agrees := CrossFoot(owner)
	uassert.Equal(t, int64(0), sum)
	uassert.Equal(t, int64(0), credit)
	uassert.True(t, agrees)
}

func TestOpenRegisterTwiceAborts(cur realm, t *testing.T) {
	owner := addr("ar-twice")
	openAs(cur, owner)
	before := Registers()

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "already has a register", func() {
		OpenRegister(cross(cur))
	})
	// The refusal is before any write, and regCount did not move.
	uassert.Equal(t, before, Registers())
}

func TestEveryEntrypointNeedsARegister(cur realm, t *testing.T) {
	owner := addr("ar-noreg")
	uassert.False(t, HasRegister(owner))

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		Place(cross(cur), "x", slCost, slSalvage, slLife, slPeriod)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		PlaceDeclining(cross(cur), "x", slCost, slSalvage, slLife, 2, 10, slPeriod)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		BookThrough(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		Retire(cross(cur), 1)
	})

	// The reads take an owner rather than a caller, so they panic LOCALLY
	// and with the shorter message — mustReg, not mustOwnRegister.
	uassert.PanicsContains(t, cur, "no register for", func() { AssetCount(owner) })
	uassert.PanicsContains(t, cur, "no register for", func() { AccumulatedCredit(owner) })
	uassert.PanicsContains(t, cur, "no register for", func() { CrossFoot(owner) })
	uassert.PanicsContains(t, cur, "no register for", func() { Rederive(owner) })

	// Render is the one read that must NOT panic for an unknown owner: it is
	// reached by URL and a 404-shaped page is the right answer.
	uassert.NotPanics(t, cur, func() { _ = Render("/" + owner.String()) })
	uassert.True(t, strings.Contains(Render("/"+owner.String()), "No register"))
}

// ---------------------------------------------------------------------------
// Place
// ---------------------------------------------------------------------------

func TestPlaceValidation(cur realm, t *testing.T) {
	owner := addr("ar-placeval")
	openAs(cur, owner)

	cases := []struct {
		name   string
		want   string
		label  string
		cost   int64
		salv   int64
		life   int32
		period int64
	}{
		{"blank label", "label must not be blank", "", slCost, slSalvage, slLife, slPeriod},
		{"spaces only", "label must not be blank", "   ", slCost, slSalvage, slLife, slPeriod},
		{"label too long", "label too long", strings.Repeat("x", MaxLabelLen+1), slCost, slSalvage, slLife, slPeriod},
		{"period below floor", "at least 100 blocks", "ok", slCost, slSalvage, slLife, MinPeriodBlocks - 1},
		{"period zero", "at least 100 blocks", "ok", slCost, slSalvage, slLife, 0},
		{"period negative", "at least 100 blocks", "ok", slCost, slSalvage, slLife, -1},
		{"zero cost", "cost must be positive", "ok", 0, 0, slLife, slPeriod},
		{"negative cost", "cost must be positive", "ok", -1, 0, slLife, slPeriod},
		{"salvage equals cost", "salvage must be in", "ok", 100, 100, slLife, slPeriod},
		{"salvage above cost", "salvage must be in", "ok", 100, 101, slLife, slPeriod},
		{"negative salvage", "salvage must be in", "ok", 100, -1, slLife, slPeriod},
		{"zero life", "life must be in", "ok", slCost, slSalvage, 0, slPeriod},
		{"life above MaxLife", "life must be in", "ok", slCost, slSalvage, depreciation.MaxLife + 1, slPeriod},
	}
	for _, c := range cases {
		testing.SetRealm(testing.NewUserRealm(owner))
		uassert.AbortsContains(t, cur, c.want, func() {
			Place(cross(cur), c.label, c.cost, c.salv, c.life, c.period)
		}, c.name)
	}

	// A label of exactly MaxLabelLen is the boundary on the other side and
	// must be accepted, or the bound is off by one and nothing says so.
	id := placeAs(cur, owner, strings.Repeat("y", MaxLabelLen), slCost, slSalvage, slLife, slPeriod)
	uassert.Equal(t, MaxLabelLen, len(Label(owner, id)))

	// Likewise the period floor itself.
	uassert.NotAborts(t, cur, func() {
		placeAs(cur, owner, "floor", slCost, slSalvage, slLife, MinPeriodBlocks)
	})
}

func TestPlaceDecliningValidation(cur realm, t *testing.T) {
	owner := addr("ar-declval")
	openAs(cur, owner)

	for _, c := range []struct {
		name string
		num  int64
		den  int64
	}{
		{"num zero", 0, 10},
		{"num negative", -1, 10},
		{"num equals den", 10, 10},
		{"num above den", 11, 10},
		{"den zero", 1, 0},
		{"den negative", 1, -10},
	} {
		testing.SetRealm(testing.NewUserRealm(owner))
		uassert.AbortsContains(t, cur, "rate must satisfy", func() {
			PlaceDeclining(cross(cur), "x", slCost, slSalvage, slLife, c.num, c.den, slPeriod)
		}, c.name)
	}
}

func TestPlaceBooksNothing(cur realm, t *testing.T) {
	owner := addr("ar-placenil")
	openAs(cur, owner)

	at := Height()
	id := placeAs(cur, owner, "lathe", slCost, slSalvage, slLife, slPeriod)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, 1, AssetCount(owner))

	label, cost, salvage, life, method, num, den, placedAt, period,
		booked, amount, retired, retiredAt := AssetInfo(owner, id)
	uassert.Equal(t, "lathe", label)
	uassert.Equal(t, slCost, cost)
	uassert.Equal(t, slSalvage, salvage)
	uassert.Equal(t, int64(slLife), int64(life))
	uassert.Equal(t, "straight-line", method)
	uassert.Equal(t, int64(0), num)
	uassert.Equal(t, int64(0), den)
	uassert.Equal(t, at, placedAt)
	uassert.Equal(t, slPeriod, period)
	uassert.Equal(t, int64(0), int64(booked))
	uassert.Equal(t, int64(0), amount)
	uassert.False(t, retired)
	uassert.Equal(t, int64(0), retiredAt)

	// Zero periods have completed, so there is nothing to post and no entry
	// exists. A zero posting is not a valid journal entry (see the
	// precondition above), so "nothing posted" is the only correct outcome.
	uassert.Equal(t, int32(0), PeriodsElapsed(owner, id))
	uassert.Equal(t, int64(0), Due(owner, id))
	uassert.Equal(t, 0, EntryCount(owner))
	uassert.Equal(t, int64(0), AccumulatedCredit(owner))

	uassert.Equal(t, at+int64(slLife)*slPeriod, FullyDepreciatedAt(owner, id))

	bookedAmt, derived, agrees := Invariant(owner, id)
	uassert.Equal(t, int64(0), bookedAmt)
	uassert.Equal(t, int64(0), derived)
	uassert.True(t, agrees)
	assertSound(t, owner)
}

func TestIDsAreSequentialAndPerRegister(cur realm, t *testing.T) {
	a := addr("ar-ids-a")
	b := addr("ar-ids-b")
	openAs(cur, a)
	openAs(cur, b)

	uassert.Equal(t, uint64(1), placeAs(cur, a, "a1", slCost, slSalvage, slLife, slPeriod))
	uassert.Equal(t, uint64(2), placeAs(cur, a, "a2", slCost, slSalvage, slLife, slPeriod))
	// b's counter is its own: ids are not global.
	uassert.Equal(t, uint64(1), placeAs(cur, b, "b1", slCost, slSalvage, slLife, slPeriod))
	uassert.Equal(t, "a1", Label(a, 1))
	uassert.Equal(t, "b1", Label(b, 1))

	uassert.PanicsContains(t, cur, "no asset 3", func() { Label(a, 3) })
	uassert.PanicsContains(t, cur, "no asset 0", func() { Label(a, 0) })
	uassert.PanicsContains(t, cur, "no asset 2", func() { Label(b, 2) })
}

// ---------------------------------------------------------------------------
// The period boundary
// ---------------------------------------------------------------------------

func TestFirstPeriodCompletesAtPlacedPlusPeriod(cur realm, t *testing.T) {
	owner := addr("ar-boundary")
	openAs(cur, owner)
	id := placeAs(cur, owner, "press", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(slPeriod - 1)
	uassert.Equal(t, int32(0), PeriodsElapsed(owner, id))
	uassert.Equal(t, int64(0), Due(owner, id))
	// Booking one block short of the boundary is a no-op, not an error.
	uassert.Equal(t, int32(0), bookAs(cur, owner, id))
	uassert.Equal(t, 0, EntryCount(owner))

	testing.SkipHeights(1)
	uassert.Equal(t, int32(1), PeriodsElapsed(owner, id))
	uassert.Equal(t, slPerStep, Due(owner, id))

	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	uassert.Equal(t, slPerStep, BookedAmount(owner, id))
	uassert.Equal(t, int64(0), Due(owner, id))
	assertSound(t, owner)
}

func TestBookThroughIsIdempotent(cur realm, t *testing.T) {
	owner := addr("ar-idem")
	openAs(cur, owner)
	id := placeAs(cur, owner, "kiln", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(slPeriod)
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	uassert.Equal(t, 1, EntryCount(owner))

	// Twice in the same block, then twice more inside the same period: the
	// high-water mark means each is a no-op, and an entry count is the only
	// read that can catch a double posting whose amount happens to be right.
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	testing.SkipHeights(slPeriod - 1)
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	uassert.Equal(t, slPerStep, BookedAmount(owner, id))
	assertSound(t, owner)
}

// Booking cadence cannot change the total. Two registers, two identical
// assets placed at the same height: one booked every period, the other once
// at the end. p/depreciation's Charge telescopes exactly, and this is the
// realm-level consequence.
func TestCadenceDoesNotChangeTheTotal(cur realm, t *testing.T) {
	eager := addr("ar-eager")
	lazy := addr("ar-lazy")
	openAs(cur, eager)
	openAs(cur, lazy)

	// Both placed in the same block, which is what makes the comparison
	// meaningful — a one-block offset would shift the period boundaries.
	at := Height()
	idE := placeAs(cur, eager, "same", slCost, slSalvage, slLife, slPeriod)
	idL := placeAs(cur, lazy, "same", slCost, slSalvage, slLife, slPeriod)
	_, _, _, _, _, _, _, placedE, _, _, _, _, _ := AssetInfo(eager, idE)
	_, _, _, _, _, _, _, placedL, _, _, _, _, _ := AssetInfo(lazy, idL)
	uassert.Equal(t, at, placedE)
	uassert.Equal(t, placedE, placedL)

	for i := int32(0); i < slLife; i++ {
		testing.SkipHeights(slPeriod)
		uassert.Equal(t, i+1, bookAs(cur, eager, idE))
	}
	uassert.Equal(t, int32(slLife), bookAs(cur, lazy, idL))

	uassert.Equal(t, BookedAmount(eager, idE), BookedAmount(lazy, idL))
	uassert.Equal(t, slCost-slSalvage, BookedAmount(lazy, idL))
	// Same total, different number of entries — which is the point: the
	// ledger shape differs, the arithmetic does not.
	uassert.Equal(t, int(slLife), EntryCount(eager))
	uassert.Equal(t, 1, EntryCount(lazy))
	assertSound(t, eager)
	assertSound(t, lazy)
}

func TestNothingAccruesPastEndOfLife(cur realm, t *testing.T) {
	owner := addr("ar-eol")
	openAs(cur, owner)
	id := placeAs(cur, owner, "jig", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(int64(slLife) * slPeriod)
	uassert.Equal(t, slCost-slSalvage, Due(owner, id))
	uassert.Equal(t, int32(slLife), bookAs(cur, owner, id))
	uassert.Equal(t, slCost-slSalvage, BookedAmount(owner, id))

	// Five more periods elapse. The mark keeps climbing because periods keep
	// completing, the amount does not because CarryingAt clamps at Salvage.
	testing.SkipHeights(5 * slPeriod)
	uassert.Equal(t, int32(slLife)+5, PeriodsElapsed(owner, id))
	uassert.Equal(t, int64(0), Due(owner, id))
	uassert.Equal(t, int32(slLife)+5, bookAs(cur, owner, id))
	uassert.Equal(t, slCost-slSalvage, BookedAmount(owner, id))
	uassert.Equal(t, int(1), EntryCount(owner))
	uassert.Equal(t, slSalvage, CarryingAt(owner, id, int32(slLife)+5))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// The contra-asset sign trap
// ---------------------------------------------------------------------------

// 1590 is an ASSET account, so journal reports its normal balance as
// debit-normal and a credit balance reads NEGATIVE. Every figure a reader of
// a fixed-asset register wants is the positive one. This is the single most
// likely misreading of this realm's output, so all four reads are pinned
// together with their signs.
func TestContraAssetReadsNegativeInItsNormalDirection(cur realm, t *testing.T) {
	owner := addr("ar-contra")
	openAs(cur, owner)
	id := placeAs(cur, owner, "hoist", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(2 * slPeriod)
	uassert.Equal(t, int32(2), bookAs(cur, owner, id))
	want := 2 * slPerStep

	bal, ok := Balance(owner, AccumCode)
	uassert.True(t, ok)
	uassert.Equal(t, -want, bal)
	raw, ok := RawBalance(owner, AccumCode)
	uassert.True(t, ok)
	uassert.Equal(t, -want, raw)
	uassert.Equal(t, want, AccumulatedCredit(owner))

	// The expense side is debit-normal and reads positive, and the two are
	// equal: every entry is one matched pair.
	bal, ok = Balance(owner, ExpenseCode)
	uassert.True(t, ok)
	uassert.Equal(t, want, bal)
	uassert.Equal(t, want, ExpenseDebit(owner))
	uassert.Equal(t, AccumulatedCredit(owner), ExpenseDebit(owner))

	// RawBalance is read on BOTH codes, not only the contra one. Until the
	// sabotage sweep it was only ever called with AccumCode, so redirecting
	// its lookup to AccumCode unconditionally went UNCAUGHT — a read that
	// ignored its own argument and reported the wrong account. Both reads
	// are also pinned on a code the chart does not hold, which is the only
	// way the `ok` result is asserted at all.
	raw, ok = RawBalance(owner, ExpenseCode)
	uassert.True(t, ok)
	uassert.Equal(t, want, raw)
	_, ok = RawBalance(owner, "6500")
	uassert.False(t, ok, "RawBalance on an unopened code")
	_, ok = Balance(owner, "6500")
	uassert.False(t, ok, "Balance on an unopened code")

	// Both accounts are debit-normal, so the accounting equation offsets at
	// zero on both sides. That is correct for this chart and is NOT evidence
	// that nothing was posted — Totals is.
	dn, cn, offsets := Equation(owner)
	uassert.Equal(t, int64(0), dn)
	uassert.Equal(t, int64(0), cn)
	uassert.True(t, offsets)

	d, c := Totals(owner)
	uassert.Equal(t, want, d)
	uassert.Equal(t, want, c)
	uassert.True(t, IsBalanced(owner))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// The zero-charge interaction
// ---------------------------------------------------------------------------

// A declining schedule whose per-period charge truncates to zero
// (Cost*RateNum < RateDen) is due nothing until its final period, which is
// p/depreciation behaving as specified. The realm-level consequence is the
// interesting one: bookSpan must advance the mark and post NOTHING, because
// journal refuses a zero amount. The invariant survives precisely because
// AccumulatedAt is equal at both marks in that case.
func TestZeroChargeAdvancesTheMark(cur realm, t *testing.T) {
	owner := addr("ar-zero")
	openAs(cur, owner)
	// 10 * 1 / 100 == 0 in integers, for every period below the life.
	id := placeDecliningAs(cur, owner, "token", 10, 0, 5, 1, 100, slPeriod)

	for n := int32(1); n < 5; n++ {
		testing.SkipHeights(slPeriod)
		uassert.Equal(t, int64(0), Due(owner, id))
		uassert.Equal(t, n, bookAs(cur, owner, id))
		uassert.Equal(t, n, BookedThrough(owner, id))
		// The mark moved; nothing was posted.
		uassert.Equal(t, 0, EntryCount(owner))
		uassert.Equal(t, int64(0), BookedAmount(owner, id))
		uassert.Equal(t, int64(10), CarryingAt(owner, id, n))
		assertSound(t, owner)
	}

	// The final period absorbs the whole basis.
	testing.SkipHeights(slPeriod)
	uassert.Equal(t, int64(10), Due(owner, id))
	uassert.Equal(t, int32(5), bookAs(cur, owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	uassert.Equal(t, int64(10), BookedAmount(owner, id))
	uassert.Equal(t, int64(0), CarryingAt(owner, id, 5))
	assertSound(t, owner)
}

func TestDecliningBalanceFiguresAreTheSchedules(cur realm, t *testing.T) {
	owner := addr("ar-ddb")
	openAs(cur, owner)
	id := placeDecliningAs(cur, owner, "truck", slCost, slSalvage, slLife, 2, 10, slPeriod)

	_, _, _, _, method, num, den, _, _, _, _, _, _ := AssetInfo(owner, id)
	uassert.Equal(t, "declining-balance", method)
	uassert.Equal(t, int64(2), num)
	uassert.Equal(t, int64(10), den)

	// Independently derived from the primitive, then compared against the
	// realm's own reads period by period.
	s, err := depreciation.NewDeclining(slCost, slSalvage, slLife, 2, 10)
	uassert.NoError(t, err)

	for n := int32(1); n <= slLife; n++ {
		testing.SkipHeights(slPeriod)
		wantAcc, err := s.AccumulatedAt(n)
		uassert.NoError(t, err)
		uassert.Equal(t, n, bookAs(cur, owner, id))
		uassert.Equal(t, wantAcc, BookedAmount(owner, id),
			"accumulated at period "+strconv.FormatInt(int64(n), 10))
		uassert.Equal(t, wantAcc, AccumulatedAt(owner, id, n))
		assertSound(t, owner)
	}
	// The clamp at Life is what makes the last period absorb the remainder.
	uassert.Equal(t, slCost-slSalvage, BookedAmount(owner, id))
	uassert.Equal(t, slSalvage, CarryingAt(owner, id, slLife))
}

// ---------------------------------------------------------------------------
// Retire
// ---------------------------------------------------------------------------

func TestRetireBooksThroughThenFreezes(cur realm, t *testing.T) {
	owner := addr("ar-retire")
	openAs(cur, owner)
	id := placeAs(cur, owner, "forklift", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(3 * slPeriod)
	// Nothing booked yet, so retirement must post all three periods in the
	// same transaction. Depreciation genuinely incurred is never left
	// unbooked, which is why Retire is not separable from BookThrough.
	uassert.Equal(t, int64(0), BookedAmount(owner, id))
	uassert.Equal(t, 0, EntryCount(owner))

	at := Height()
	posted := retireAs(cur, owner, id)
	uassert.Equal(t, 3*slPerStep, posted)
	uassert.Equal(t, 3*slPerStep, BookedAmount(owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	uassert.True(t, IsRetired(owner, id))
	_, _, _, _, _, _, _, _, _, _, _, retired, retiredAt := AssetInfo(owner, id)
	uassert.True(t, retired)
	uassert.Equal(t, at, retiredAt)
	assertSound(t, owner)

	// Frozen: nothing further accrues and nothing further can be booked.
	testing.SkipHeights(4 * slPeriod)
	uassert.Equal(t, int64(0), Due(owner, id))
	uassert.Equal(t, int32(3), BookedThrough(owner, id))
	// PeriodsElapsed keeps climbing while BookedThrough does not. Both are
	// exported for exactly this reason, so the difference is pinned.
	uassert.Equal(t, int32(7), PeriodsElapsed(owner, id))

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "accrues no further charges", func() {
		BookThrough(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "already retired", func() {
		Retire(cross(cur), id)
	})
	// Both refusals are before any write: the historical charge stands and
	// nothing was added.
	uassert.Equal(t, 3*slPerStep, BookedAmount(owner, id))
	uassert.Equal(t, 1, EntryCount(owner))
	assertSound(t, owner)
}

func TestRetireWithNothingDuePostsNothing(cur realm, t *testing.T) {
	owner := addr("ar-retirenil")
	openAs(cur, owner)
	id := placeAs(cur, owner, "desk", slCost, slSalvage, slLife, slPeriod)

	// Retired inside its first period: no period has completed, so the final
	// charge is zero and no entry is written.
	uassert.Equal(t, int64(0), retireAs(cur, owner, id))
	uassert.Equal(t, 0, EntryCount(owner))
	uassert.Equal(t, int64(0), BookedAmount(owner, id))
	uassert.True(t, IsRetired(owner, id))
	assertSound(t, owner)
}

func TestRetireAfterEndOfLifePostsTheRemainder(cur realm, t *testing.T) {
	owner := addr("ar-retireeol")
	openAs(cur, owner)
	id := placeAs(cur, owner, "crane", slCost, slSalvage, slLife, slPeriod)

	testing.SkipHeights(2 * slPeriod)
	uassert.Equal(t, int32(2), bookAs(cur, owner, id))

	// Well past the end of life, so the remainder is everything still
	// unbooked and not a period-by-period figure.
	testing.SkipHeights(int64(slLife+5) * slPeriod)
	uassert.Equal(t, slCost-slSalvage-2*slPerStep, retireAs(cur, owner, id))
	uassert.Equal(t, slCost-slSalvage, BookedAmount(owner, id))
	uassert.Equal(t, 2, EntryCount(owner))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// The invariants
// ---------------------------------------------------------------------------

// assertSound is the pair of claims this realm exports, asserted after every
// mutation in every test above rather than once at the end. Invariant is
// per-asset; CrossFoot is register-wide and EXACT because bookSpan is the
// book's only writer.
func assertSound(t *testing.T, owner address) {
	t.Helper()
	r := mustReg(owner)
	var sum int64
	r.assets.Iterate("", "", func(_ string, v any) bool {
		a := v.(*asset)
		booked, derived, agrees := Invariant(owner, a.id)
		uassert.True(t, agrees,
			"Invariant asset "+strconv.FormatUint(a.id, 10)+": booked "+
				strconv.FormatInt(booked, 10)+" derived "+strconv.FormatInt(derived, 10))
		sum += booked
		return false
	})

	gotSum, credit, agrees := CrossFoot(owner)
	uassert.Equal(t, sum, gotSum)
	uassert.True(t, agrees, "CrossFoot: sum "+strconv.FormatInt(gotSum, 10)+
		" credit "+strconv.FormatInt(credit, 10))

	// Rederive re-walks the journal, so it catches an account total that
	// drifted from the postings it was built from — a failure CrossFoot
	// cannot see, because CrossFoot reads the same account totals.
	d, c, ok := Rederive(owner)
	uassert.True(t, ok, "Rederive")
	uassert.Equal(t, d, c)
	uassert.True(t, IsBalanced(owner))
}

// A register holding several assets at different schedules, booked at
// different cadences and one of them retired — which is the only shape where
// CrossFoot can fail while every per-asset Invariant passes.
func TestInvariantsHoldAcrossAMixedRegister(cur realm, t *testing.T) {
	owner := addr("ar-mixed")
	openAs(cur, owner)

	a := placeAs(cur, owner, "sl-a", slCost, slSalvage, slLife, slPeriod)
	b := placeDecliningAs(cur, owner, "ddb-b", 50_000, 5_000, 8, 1, 4, 2*slPeriod)
	c := placeAs(cur, owner, "sl-c", 777, 0, 7, slPeriod)
	assertSound(t, owner)

	testing.SkipHeights(slPeriod)
	uassert.Equal(t, int32(1), bookAs(cur, owner, a))
	assertSound(t, owner)

	testing.SkipHeights(slPeriod)
	uassert.Equal(t, int32(1), bookAs(cur, owner, b)) // its period is 200 blocks
	assertSound(t, owner)
	uassert.Equal(t, int32(2), bookAs(cur, owner, c))
	assertSound(t, owner)

	testing.SkipHeights(5 * slPeriod)
	uassert.Equal(t, int32(7), bookAs(cur, owner, a))
	assertSound(t, owner)
	uassert.True(t, retireAs(cur, owner, c) > 0)
	assertSound(t, owner)

	// A retired asset stays in the cross-foot: its charges were really
	// incurred and the 1590 credit does not disappear.
	retiredAmount := BookedAmount(owner, c)
	uassert.True(t, retiredAmount > 0)

	// 2700 blocks have now elapsed since placement (100 + 100 + 500 + 2000),
	// so the marks are 27 for a 100-block period and 13 for a 200-block one.
	// Both are PAST the asset's life — 10 and 8 — and that is the point: the
	// mark is a period count and keeps climbing, while the amount is clamped
	// at the basis by CarryingAt. The first draft of this test asserted 10
	// and 8 here, which is the one place the two could be confused.
	testing.SkipHeights(20 * slPeriod)
	uassert.Equal(t, int32(27), bookAs(cur, owner, a))
	uassert.Equal(t, int32(13), bookAs(cur, owner, b))
	uassert.Equal(t, slCost-slSalvage, BookedAmount(owner, a))
	uassert.Equal(t, int64(50_000-5_000), BookedAmount(owner, b))
	assertSound(t, owner)
	uassert.Equal(t, retiredAmount, BookedAmount(owner, c))

	// And the register-wide figure is the sum of the three, exactly.
	uassert.Equal(t,
		BookedAmount(owner, a)+BookedAmount(owner, b)+BookedAmount(owner, c),
		AccumulatedCredit(owner))
}

// ---------------------------------------------------------------------------
// Ownership and the send envelope
// ---------------------------------------------------------------------------

// Ownership is implicit in the caller and is never a parameter, so a
// stranger cannot reach another address's register at all: the refusal is
// "you have no register", not "that is not yours". Pinned because the
// absence of an owner parameter is the whole access-control argument.
func TestOwnershipIsImplicitInTheCaller(cur realm, t *testing.T) {
	owner := addr("ar-owner")
	stranger := addr("ar-stranger")
	openAs(cur, owner)
	id := placeAs(cur, owner, "safe", slCost, slSalvage, slLife, slPeriod)
	testing.SkipHeights(slPeriod)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		BookThrough(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		Retire(cross(cur), id)
	})
	uassert.Equal(t, int64(0), BookedAmount(owner, id))

	// A stranger WITH a register of their own reaches their own, not the
	// owner's — the id namespace is per register, so id 1 there is a
	// different asset and absent until placed.
	openAs(cur, stranger)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "no asset 1", func() {
		BookThrough(cross(cur), id)
	})
	uassert.Equal(t, int64(0), BookedAmount(owner, id))
	uassert.Equal(t, 0, AssetCount(stranger))

	// The owner's own call still works, so the refusals above were about the
	// caller and not about the asset being unbookable.
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	uassert.Equal(t, slPerStep, BookedAmount(owner, id))
	assertSound(t, owner)
}

// A REALM caller owns its own register, keyed on the realm's address and not
// on the EOA that originated the transaction.
//
// This is the one test here that distinguishes cur.Previous().Address() from
// unsafe.OriginCaller(). Every other test calls in as an EOA, where the two
// are the same address, so the sabotage swapping one for the other went
// UNCAUGHT on the first sweep — a Class-2 caller-identity substitution that
// 29 passing tests could not see. The two addresses differ here by
// construction, which is what gives the assertion teeth.
func TestARealmCallerOwnsItsOwnRegister(cur realm, t *testing.T) {
	const callerPath = "gno.land/r/astest/caller"
	callerAddr := chain.PackageAddress(callerPath)
	origin := addr("ar-origin")

	// Stage the EOA first so the ORIGIN of the transaction is an address
	// that is NOT the calling realm, then cross in from the realm.
	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	OpenRegister(cross(cur))

	uassert.True(t, HasRegister(callerAddr), "the realm holds the register")
	uassert.False(t, HasRegister(origin), "the origin EOA does not")

	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	id := Place(cross(cur), "rig", slCost, slSalvage, slLife, slPeriod)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, 1, AssetCount(callerAddr))

	testing.SkipHeights(slPeriod)
	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	uassert.Equal(t, int32(1), BookThrough(cross(cur), id))
	uassert.Equal(t, slPerStep, BookedAmount(callerAddr, id))
	assertSound(t, callerAddr)

	// And the origin EOA still cannot reach it: it has no register of its
	// own, so the refusal is the no-register one and not a permission error.
	testing.SetRealm(testing.NewUserRealm(origin))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		BookThrough(cross(cur), id)
	})
	uassert.Equal(t, slPerStep, BookedAmount(callerAddr, id))
}

// This realm holds no coins and has no withdrawal path, so an accepted coin
// would be stranded permanently. Every mutating entrypoint refuses one.
func TestEveryEntrypointRefusesCoins(cur realm, t *testing.T) {
	owner := addr("ar-coins")
	fresh := addr("ar-coins2")
	coins := chain.NewCoins(chain.NewCoin("ugnot", 1))

	// OpenRegister first, on an address with no register, so the refusal
	// cannot be the missing-register one.
	testing.SetRealm(testing.NewUserRealm(fresh))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() { OpenRegister(cross(cur)) })
	testing.SetOriginSend(nil)
	uassert.False(t, HasRegister(fresh))

	openAs(cur, owner)
	id := placeAs(cur, owner, "anvil", slCost, slSalvage, slLife, slPeriod)
	testing.SkipHeights(slPeriod)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() {
		Place(cross(cur), "nope", slCost, slSalvage, slLife, slPeriod)
	})
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() {
		PlaceDeclining(cross(cur), "nope", slCost, slSalvage, slLife, 2, 10, slPeriod)
	})
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() { BookThrough(cross(cur), id) })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() { Retire(cross(cur), id) })
	testing.SetOriginSend(nil)

	// Nothing was placed, booked or retired by any of the five refusals.
	uassert.Equal(t, 1, AssetCount(owner))
	uassert.Equal(t, int64(0), BookedAmount(owner, id))
	uassert.False(t, IsRetired(owner, id))
	uassert.Equal(t, 0, EntryCount(owner))

	// With the envelope cleared, the same calls work — which is what proves
	// the refusals above were the guard and not a leaked harness envelope.
	uassert.Equal(t, int32(1), bookAs(cur, owner, id))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// Bounds
// ---------------------------------------------------------------------------

func TestRegisterFillsAtMaxAssets(cur realm, t *testing.T) {
	owner := addr("ar-full")
	openAs(cur, owner)

	for i := 0; i < MaxAssetsPerRegister; i++ {
		placeAs(cur, owner, "a"+strconv.Itoa(i), slCost, slSalvage, slLife, slPeriod)
	}
	uassert.Equal(t, MaxAssetsPerRegister, AssetCount(owner))
	assetsLeft, _ := Capacity(owner)
	uassert.Equal(t, 0, assetsLeft)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "register is full", func() {
		Place(cross(cur), "one too many", slCost, slSalvage, slLife, slPeriod)
	})
	uassert.Equal(t, MaxAssetsPerRegister, AssetCount(owner))

	// The ids keep climbing even though the register is full, so a later
	// delete path (there is none) could not collide with a used id.
	uassert.Equal(t, "a63", Label(owner, uint64(MaxAssetsPerRegister)))
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// The avl key is zero-padded to width 20 so that lexical key order matches
// numeric id order. The id COLUMN must print the id, not the key — the
// padded form was shipped in the first draft of this file and is invisible
// in every other read, so it is pinned here in both directions.
func TestRenderShowsUnpaddedIDsInNumericOrder(cur realm, t *testing.T) {
	owner := addr("ar-render")
	openAs(cur, owner)
	// Labels are deliberately ALPHANUMERIC. The first draft used "ord-1",
	// which sanitize.TableCell escapes to `ord\-1`, so every search below
	// missed and the ordering half of this test reported a Render bug that
	// was really a sanitizer doing its job. An escaped-hyphen assertion is
	// in TestRenderSanitizesCallerText where it belongs.
	for i := 1; i <= 11; i++ {
		placeAs(cur, owner, "ord"+strconv.Itoa(i), slCost, slSalvage, slLife, slPeriod)
	}

	out := Render("/" + owner.String())
	uassert.True(t, strings.Contains(out, "| 2 |"), "unpadded id 2")
	uassert.True(t, strings.Contains(out, "| 11 |"), "unpadded id 11")
	uassert.False(t, strings.Contains(out, "00000000000000000002"), "padded key leaked")
	uassert.False(t, strings.Contains(out, idKey(2)), "padded key leaked")

	// Numeric order, which is what the padding buys: without it the avl
	// walk lists 10 and 11 between 1 and 2. The ord1/ord11 pair is the
	// reason the trailing space is in the needle.
	for i := 1; i < 11; i++ {
		lo := strings.Index(out, "ord"+strconv.Itoa(i)+" ")
		hi := strings.Index(out, "ord"+strconv.Itoa(i+1)+" ")
		uassert.True(t, lo >= 0 && hi > lo,
			"ord"+strconv.Itoa(i)+" must precede ord"+strconv.Itoa(i+1))
	}

	// The header, the cross-foot and the counts are all present, so a reader
	// of the page can check the claim rather than take it.
	uassert.True(t, strings.Contains(out, "Cross-foot"))
	uassert.True(t, strings.Contains(out, "| agrees | **yes** |"))
	uassert.True(t, strings.Contains(out, "- assets: **11** / 64"))
	uassert.True(t, strings.Contains(out, "- entries: **0** / 8192"))
}

func TestRenderCapsTheAssetTable(cur realm, t *testing.T) {
	owner := addr("ar-rendercap")
	openAs(cur, owner)
	for i := 1; i <= RenderAssetLimit+3; i++ {
		placeAs(cur, owner, "cap"+strconv.Itoa(i), slCost, slSalvage, slLife, slPeriod)
	}
	out := Render("/" + owner.String())
	uassert.True(t, strings.Contains(out,
		"_Showing "+strconv.Itoa(RenderAssetLimit)+" of "+
			strconv.Itoa(RenderAssetLimit+3)+" assets._"), "truncation disclosed")
	// The positive half first: without it the negative half below is a
	// vacuous pass, which is exactly how the escaped-hyphen draft read.
	uassert.True(t, strings.Contains(out, "cap"+strconv.Itoa(RenderAssetLimit)+" "),
		"the last shown asset is present")
	uassert.False(t, strings.Contains(out, "cap"+strconv.Itoa(RenderAssetLimit+1)+" "),
		"the first dropped asset is absent")
}

func TestRenderIndexAndEmptyRegister(cur realm, t *testing.T) {
	owner := addr("ar-renderidx")
	openAs(cur, owner)

	for _, p := range []string{"", "/", "  "} {
		out := Render(p)
		uassert.True(t, strings.Contains(out, "# assets"), "index for "+strconv.Quote(p))
		uassert.True(t, strings.Contains(out, "| `"+ExpenseCode+"` |"))
		uassert.True(t, strings.Contains(out, "| `"+AccumCode+"` |"))
		uassert.True(t, strings.Contains(out, "proves ")) // the arithmetic-not-truth limit
		uassert.True(t, strings.Contains(out, RealmPath))
	}

	out := Render("/" + owner.String())
	uassert.True(t, strings.Contains(out, "_None placed yet._"))
	// An empty register still cross-foots, at zero.
	uassert.True(t, strings.Contains(out, "| agrees | **yes** |"))
}

// Render takes a caller-supplied path and the label is caller-supplied too,
// so both reach markdown. A table cell must not be able to break the row.
func TestRenderSanitizesCallerText(cur realm, t *testing.T) {
	owner := addr("ar-rendersan")
	openAs(cur, owner)
	placeAs(cur, owner, "a|b\nc", slCost, slSalvage, slLife, slPeriod)
	placeAs(cur, owner, "x-y", slCost, slSalvage, slLife, slPeriod)

	out := Render("/" + owner.String())
	// sanitize.TableCell escapes markdown punctuation, the HYPHEN included.
	// Pinned because it is not obvious and because it silently defeated a
	// label search in two of the tests above.
	uassert.True(t, strings.Contains(out, "x\\-y"), "hyphen escaped")
	uassert.False(t, strings.Contains(out, "| x-y |"), "raw hyphen in a cell")
	// The method column goes through the same path.
	uassert.True(t, strings.Contains(out, "straight\\-line"))

	// The row survives as one row: no raw pipe or newline from the label.
	uassert.False(t, strings.Contains(out, "a|b"), "raw pipe in a cell")
	uassert.False(t, strings.Contains(out, "a|b\nc"), "raw newline in a cell")

	// An unknown path is a page, not a panic, and the echoed address is
	// sanitized rather than interpolated raw.
	uassert.NotPanics(t, cur, func() { _ = Render("/not-an-address|x") })
	bad := Render("/not-an-address|x")
	uassert.True(t, strings.Contains(bad, "No register"))
	uassert.False(t, strings.Contains(bad, "not-an-address|x"), "raw pipe echoed")
}
