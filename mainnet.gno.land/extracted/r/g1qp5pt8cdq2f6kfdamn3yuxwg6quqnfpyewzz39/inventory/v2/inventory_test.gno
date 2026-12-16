package inventory

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/lots"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// HARNESS NOTES. Carried from the books, invoices, payroll and assets suites —
// measured there, and the second bites hardest here:
//
//   - testing.SetRealm records the override per FRAME INDEX. Stage the caller
//     INLINE in this test function's own frame before the uassert call, or
//     inside a helper that stages and calls in one frame of its own. Staging
//     inside a uassert closure does not take.
//
//   - Realm globals PERSIST across tests in one run, and this realm has NO
//     delete path at all: a register, once opened, is permanent, and so is
//     every item in it and every lot in those items. There is therefore no
//     begin()/tidy() pair to be had and no way to reset. EVERY TEST GETS ITS
//     OWN OWNER ADDRESS. That is not tidiness — OpenRegister aborts on a
//     second call for the same address, so two tests sharing an owner would
//     make the later one's result depend on test ordering.
//
//   - regCount is global and monotone for the same reason, so Registers() is
//     asserted in DELTA form only. An absolute assertion would pass today and
//     break the moment a test is added above it.
//
//   - The SEND envelope is process-global: a staged envelope must be cleared
//     with SetOriginSend(nil) before the next call, or refuseCoins fires on an
//     unrelated assertion and the test reports the harness leak as the guard
//     working.
//
//   - Aborts* vs Panics* is chosen by the CALL SHAPE, not by the code under
//     test. A crossing entrypoint invoked as F(cross(cur), ...) crosses a realm
//     boundary, so its panic is an ABORT. A plain read like OnHand(owner, sku)
//     takes no realm parameter and is a local call from this same package, so
//     its panic never crosses and Aborts* cannot see it at all — those use
//     Panics*. Render() is in the second class.
//
//   - A panic caught by uassert does NOT roll back realm globals here, whereas
//     on-chain the whole transaction reverts. THIS MATTERS MORE IN THIS REALM
//     THAN IN ITS SIBLINGS, because Receive and Ship mutate the pool BEFORE
//     posting and rely on panic-revert for atomicity. Every refusal asserted
//     below is therefore either strictly before this realm writes anything, or
//     asserts the untouched state directly rather than relying on a rollback
//     that does not happen in a unit test. The one case where the pool would
//     be mutated and the post would then fail is the book-full case. This note
//     used to say that case was NOT exercised at all, which conflated two
//     questions: the REFUSAL is chain-true and testable, and only the POOL's
//     state after it is a harness artifact. It is now exercised, at
//     TestTheEntryCapRefusesAndPostsNothing, which asserts the refusal and the
//     unmoved LEDGER and asserts nothing about the pool. What remains a
//     declared limit in AUDIT.md is the atomicity, not the refusal.
//
//   - Heights matter in exactly two places — the `at` on a posting and an
//     item's addedAt — so most of this suite ignores them. The two that do not
//     (TestAnItemsHeightIsItsOwnNotTheRegisters and
//     TestAPostingCarriesTheHeightItWasMadeAt) call testing.SkipHeights, which
//     REPLACES the whole context rather than editing it:
//     SetContext(Context{Height, Time}) drops OriginCaller and CurrentRealm.
//     Skip FIRST and stage the caller after, or the call arrives from the zero
//     address. The skip is process-global and monotone, so both tests are at
//     the END of the file and assert height DELTAS, never absolutes.

func addr(label string) address { return testutils.TestAddress(label) }

// --- call helpers: one frame each, staging and calling together ---

func openAs(cur realm, from address) {
	testing.SetRealm(testing.NewUserRealm(from))
	OpenRegister(cross(cur))
}

func addFIFOAs(cur realm, from address, sku, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	AddFIFO(cross(cur), sku, name)
}

func addLIFOAs(cur realm, from address, sku, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	AddLIFO(cross(cur), sku, name)
}

func addWAVGAs(cur realm, from address, sku, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	AddWAVG(cross(cur), sku, name)
}

func receiveAs(cur realm, from address, sku string, qty, cost int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Receive(cross(cur), sku, qty, cost)
}

func shipAs(cur realm, from address, sku string, qty int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Ship(cross(cur), sku, qty)
}

func renameAs(cur realm, from address, sku, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	Rename(cross(cur), sku, name)
}

// assertSound checks every exported invariant of a register at once. It is
// called after every state-changing sequence below, which is what makes the
// individual tests short without making them narrow.
func assertSound(t *testing.T, owner address) {
	t.Helper()

	inv, cogs, contrib, offsets := CrossFoot(owner)
	uassert.True(t, inv, "1300 agrees with the sum of items' cost on hand")
	uassert.True(t, cogs, "5000 agrees with the sum of items' charged cost")
	uassert.True(t, contrib, "3900 agrees with the sum of items' received cost")
	uassert.True(t, offsets, "the accounting equation offsets")
	uassert.True(t, IsBalanced(owner), "the book balances")

	_, _, agrees := Rederive(owner)
	uassert.True(t, agrees, "the book re-derives from its own journal")

	// The plug identity: 1300 + 5000 == 3900. It is the register-wide
	// restatement of every pool's cost cross-foot, so it is checked here
	// rather than only per item.
	uassert.Equal(t, ContributedCredit(owner),
		InventoryDebit(owner)+COGSDebit(owner),
		"inventory plus cost of goods sold equals contributed")

	for _, sku := range SKUs(owner, "", MaxItemsPerRegister) {
		_, _, ok := Invariant(owner, sku)
		uassert.True(t, ok, "posted COGS equals the pool's charge for "+sku)
		_, _, rok := InvariantReceipts(owner, sku)
		uassert.True(t, rok, "posted receipts equal the pool's receipts for "+sku)
		_, _, _, foots := ItemCrossFoot(owner, sku)
		uassert.True(t, foots, "the cost identity foots for "+sku)
		_, _, _, qfoots := ItemCrossFootQty(owner, sku)
		uassert.True(t, qfoots, "the quantity identity foots for "+sku)
	}
}

// The numbers nearly every test uses. Two receipts at DIFFERENT unit costs,
// chosen so that FIFO, LIFO and weighted average all give different, exact
// answers for the same shipment — a wrong charge cannot hide inside integer
// truncation.
//
//	lot A: 10 units costing 100  -> unit 10
//	lot B: 10 units costing 200  -> unit 20
//	ship 5: FIFO 50, LIFO 100, WAVG 75
const (
	qtyA  = int64(10)
	costA = int64(100)
	qtyB  = int64(10)
	costB = int64(200)

	shipQty  = int64(5)
	fifoCost = int64(50)
	lifoCost = int64(100)
	wavgCost = int64(75)
)

// ---------------------------------------------------------------------------
// Preconditions this suite relies on, proven rather than assumed
// ---------------------------------------------------------------------------

// maxInt64 is a precondition of both counter guards, so it is pinned by
// BEHAVIOUR rather than by a test that restates the literal: a test asserting
// maxInt64 == 9223372036854775807 would be a copy of the declaration and would
// still pass if both were wrong together.
// The increment goes through a VARIABLE and not the constant: `maxInt64 + 1`
// written against the constant is a compile error — "overflows int64" — so the
// behavioural pin is only expressible on a runtime value. A reader who "fixes"
// this back to the constant form gets a build failure, not a weaker test.
func TestMaxInt64IsTheInt64Maximum(t *testing.T) {
	v := maxInt64
	uassert.True(t, v > 0, "maxInt64 is positive")
	uassert.True(t, v+1 < 0, "incrementing maxInt64 wraps negative")
}

// The realm's chart is 1300, 5000 and 3900, and the package doc says the
// LEADING DIGIT fixes the kind. journal itself does NOT enforce that — Open
// validates length, kind and collision only — so the convention lives in the
// consuming realm. Both halves are pinned here: the half journal guarantees,
// and the half it does not, which is why the codes had to be chosen against
// the convention rather than discovered by a failing Open.
func TestChartPreconditions(t *testing.T) {
	b := journal.MustNew(3, 8)
	b.MustOpen(InventoryCode, InventoryName, journal.Asset)
	b.MustOpen(COGSCode, COGSName, journal.Expense)
	b.MustOpen(ContribCode, ContribName, journal.Equity)

	a, ok := b.Account(InventoryCode)
	uassert.True(t, ok)
	uassert.Equal(t, "asset", a.Kind.String())
	uassert.True(t, a.Kind.IsDebitNormal(), "1300 is debit-normal")

	c, ok := b.Account(COGSCode)
	uassert.True(t, ok)
	uassert.Equal(t, "expense", c.Kind.String())
	uassert.True(t, c.Kind.IsDebitNormal(), "5000 is debit-normal")

	e, ok := b.Account(ContribCode)
	uassert.True(t, ok)
	uassert.Equal(t, "equity", e.Kind.String())
	uassert.False(t, e.Kind.IsDebitNormal(), "3900 is credit-normal")

	// journal would have accepted a six-series code just as happily, which is
	// the half of the convention this realm has to carry itself.
	//
	// It needs its OWN book with room for a fourth account. Written against
	// `b` — capped at 3, exactly the chart — this assertion was red with
	// "journal: account cap reached", and that is the instructive part: the
	// open WAS refused, so an assertion phrased as "journal did not object"
	// would have reported a verdict about the CAP while claiming one about the
	// numbering convention. The cap is asserted separately below, so the two
	// can no longer stand in for each other.
	room := journal.MustNew(4, 8)
	room.MustOpen(InventoryCode, InventoryName, journal.Asset)
	room.MustOpen(COGSCode, COGSName, journal.Expense)
	room.MustOpen(ContribCode, ContribName, journal.Equity)
	uassert.NoError(t, room.Open("6000", "Not a real account", journal.Expense),
		"journal does not police the leading digit")

	// And the cap that masked it, by its own sentinel.
	uassert.ErrorIs(t, b.Open("6000", "Not a real account", journal.Expense),
		journal.ErrChartFull, "the chart's book is sized to the chart exactly")
}

// A posting of zero is refused by journal, which is WHY Receive and Ship skip
// the post rather than special-casing it as a courtesy. If this ever starts
// succeeding, the skip becomes a behaviour change rather than a workaround and
// both entrypoints must be revisited.
func TestJournalRefusesAZeroPosting(t *testing.T) {
	b := journal.MustNew(3, 8)
	b.MustOpen(InventoryCode, InventoryName, journal.Asset)
	b.MustOpen(ContribCode, ContribName, journal.Equity)

	_, err := b.Post(1, "zero", []journal.Posting{
		{Account: InventoryCode, Side: journal.Debit, Amount: 0},
		{Account: ContribCode, Side: journal.Credit, Amount: 0},
	})
	uassert.ErrorIs(t, err, journal.ErrInvalidAmount)
}

// p/lots accepts a cost of zero and refuses a NEGATIVE one. That asymmetry is
// what makes free goods a real case this realm has to handle rather than a
// hypothetical.
func TestLotsAcceptsZeroCostAndRefusesNegative(t *testing.T) {
	p := lots.MustNewPool(lots.FIFO, 4)
	uassert.NoError(t, p.Receive(10, 0))
	uassert.ErrorIs(t, p.Receive(10, -1), lots.ErrBadCost)
}

// This realm's per-item lot cap is deliberately far below p/lots' own limit,
// because p/lots left the cost of its O(live lots) walks unpriced and this
// realm walks every pool in a free read. The RELATION is what matters and is
// asserted; the two figures are not restated.
func TestTheLotCapIsWellBelowTheLibraryLimit(t *testing.T) {
	uassert.True(t, MaxLotsPerItem < lots.MaxLotsLimit,
		"this realm's lot cap is below p/lots' MaxLotsLimit")
	uassert.True(t, MaxItemsPerRegister > 0 && MaxLotsPerItem > 0,
		"both bounds are positive, so a register-wide walk is bounded")
}

// ---------------------------------------------------------------------------
// OpenRegister
// ---------------------------------------------------------------------------

func TestOpenRegisterOpensThreeAccountsAndNothingElse(cur realm, t *testing.T) {
	owner := addr("inv-open")
	before := Registers()

	uassert.False(t, HasRegister(owner))
	openAs(cur, owner)
	uassert.True(t, HasRegister(owner))
	uassert.Equal(t, before+1, Registers(), "exactly one register was added")

	uassert.Equal(t, 0, ItemCount(owner))
	uassert.Equal(t, 0, EntryCount(owner))
	uassert.Equal(t, int64(0), InventoryDebit(owner))
	uassert.Equal(t, int64(0), COGSDebit(owner))
	uassert.Equal(t, int64(0), ContributedCredit(owner))

	for _, code := range []string{InventoryCode, COGSCode, ContribCode} {
		_, ok := Balance(owner, code)
		uassert.True(t, ok, "account "+code+" is open")
	}
	_, ok := Balance(owner, "6000")
	uassert.False(t, ok, "no fourth account exists")

	// There is no OpenAccount entrypoint, and the book's own cap is three, so
	// the chart cannot grow. That is asserted through the realm's reads
	// because the book itself is never handed out.
	uassert.Equal(t, 3, mustReg(owner).book.AccountCount())
	uassert.Equal(t, 3, mustReg(owner).book.MaxAccounts())

	assertSound(t, owner)
}

func TestOpenRegisterRefusesASecondCall(cur realm, t *testing.T) {
	owner := addr("inv-open2")
	openAs(cur, owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "already has a register", func() { OpenRegister(cross(cur)) })
	uassert.Equal(t, 0, ItemCount(owner))
}

func TestEveryWriteNeedsARegisterFirst(cur realm, t *testing.T) {
	owner := addr("inv-noreg")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() { AddFIFO(cross(cur), "A", "a") })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() { Receive(cross(cur), "A", 1, 1) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() { Ship(cross(cur), "A", 1) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() { Rename(cross(cur), "A", "a") })

	uassert.False(t, HasRegister(owner))
}

// Ownership is implicit in the call and is never a parameter, so one owner's
// writes cannot reach another's register even though the reads are public.
func TestRegistersAreIsolated(cur realm, t *testing.T) {
	a := addr("inv-iso-a")
	b := addr("inv-iso-b")
	openAs(cur, a)
	openAs(cur, b)

	addFIFOAs(cur, a, "SHARED", "a's widget")
	receiveAs(cur, a, "SHARED", qtyA, costA)

	uassert.True(t, HasItem(a, "SHARED"))
	uassert.False(t, HasItem(b, "SHARED"), "b's register is untouched")
	uassert.Equal(t, 1, ItemCount(a))
	uassert.Equal(t, 0, ItemCount(b))
	uassert.Equal(t, costA, InventoryDebit(a))
	uassert.Equal(t, int64(0), InventoryDebit(b))

	// b may add the same SKU independently, and the two do not interact.
	addLIFOAs(cur, b, "SHARED", "b's widget")
	uassert.Equal(t, "fifo", Method(a, "SHARED"))
	uassert.Equal(t, "lifo", Method(b, "SHARED"))

	assertSound(t, a)
	assertSound(t, b)
}

// ---------------------------------------------------------------------------
// Adding items
// ---------------------------------------------------------------------------

func TestTheThreeAddEntrypointsFixTheMethod(cur realm, t *testing.T) {
	owner := addr("inv-methods")
	openAs(cur, owner)

	addFIFOAs(cur, owner, "F", "first in first out")
	addLIFOAs(cur, owner, "L", "last in first out")
	addWAVGAs(cur, owner, "W", "weighted average")

	uassert.Equal(t, "fifo", Method(owner, "F"))
	uassert.Equal(t, "lifo", Method(owner, "L"))
	uassert.Equal(t, "weighted-average", Method(owner, "W"))
	uassert.Equal(t, 3, ItemCount(owner))

	// The method is reported by the pool itself, so these are p/lots' own
	// words and not a second mapping this realm would have to keep in step.
	uassert.Equal(t, lots.FIFO.String(), Method(owner, "F"))
	uassert.Equal(t, lots.LIFO.String(), Method(owner, "L"))
	uassert.Equal(t, lots.WAVG.String(), Method(owner, "W"))

	// Nothing is posted by adding an item: an item with no receipts has no
	// cost to book.
	uassert.Equal(t, 0, EntryCount(owner))
	assertSound(t, owner)
}

// The method survives every operation, because there is no entrypoint that
// changes it. That is the fixed-at-creation claim, asserted over a full life
// rather than only at creation.
func TestTheMethodIsImmutableAcrossAnItemsLife(cur realm, t *testing.T) {
	owner := addr("inv-immut")
	openAs(cur, owner)
	addLIFOAs(cur, owner, "X", "thing")

	uassert.Equal(t, "lifo", Method(owner, "X"))
	receiveAs(cur, owner, "X", qtyA, costA)
	uassert.Equal(t, "lifo", Method(owner, "X"))
	receiveAs(cur, owner, "X", qtyB, costB)
	uassert.Equal(t, "lifo", Method(owner, "X"))
	shipAs(cur, owner, "X", shipQty)
	uassert.Equal(t, "lifo", Method(owner, "X"))
	renameAs(cur, owner, "X", "renamed thing")
	uassert.Equal(t, "lifo", Method(owner, "X"))

	assertSound(t, owner)
}

func TestADuplicateSKUIsRefused(cur realm, t *testing.T) {
	owner := addr("inv-dup")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "DUP", "original")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "already exists", func() { AddFIFO(cross(cur), "DUP", "again") })
	// Including through a different method's entrypoint — the collision is on
	// the SKU, not on the method.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "already exists", func() { AddWAVG(cross(cur), "DUP", "again") })

	uassert.Equal(t, 1, ItemCount(owner))
	uassert.Equal(t, "original", ItemName(owner, "DUP"))
	uassert.Equal(t, "fifo", Method(owner, "DUP"))
}

// SKU case is significant, and that is a decision rather than an oversight:
// folding case would mean this realm decides which SKUs collide.
func TestSKUCaseIsSignificant(cur realm, t *testing.T) {
	owner := addr("inv-case")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "sku-1", "lower")
	addFIFOAs(cur, owner, "SKU-1", "upper")

	uassert.Equal(t, 2, ItemCount(owner))
	uassert.Equal(t, "lower", ItemName(owner, "sku-1"))
	uassert.Equal(t, "upper", ItemName(owner, "SKU-1"))
}

func TestTheSKUCharsetIsEnforced(cur realm, t *testing.T) {
	owner := addr("inv-charset")
	openAs(cur, owner)

	// Every character class the charset admits, in one SKU.
	addFIFOAs(cur, owner, "aZ09._-", "all the allowed classes")
	uassert.True(t, HasItem(owner, "aZ09._-"))

	// The three that would forge a route, a column or a query string, plus a
	// space and a non-ASCII byte.
	for _, bad := range []string{"a/b", "a|b", "a#b", "a?b", "a b", "a\tb", "café", "a:b", ""} {
		testing.SetRealm(testing.NewUserRealm(owner))
		// uassert has no bare Aborts, so the assertion is on the substring
		// every checkSKU refusal shares. That is stronger than "it aborted"
		// anyway: it rules out the SKU being refused by some unrelated guard
		// further in, which is exactly what a bare Aborts would have let
		// through.
		uassert.AbortsContains(t, cur, "inventory: sku",
			func() { AddFIFO(cross(cur), bad, "nope") }, "rejected: "+bad)
	}
	uassert.Equal(t, 1, ItemCount(owner), "no bad SKU was added")

	// Blank is refused with its own message, because "may use only letters…"
	// would be a confusing thing to say about an empty string.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "must not be blank", func() { AddFIFO(cross(cur), "", "nope") })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "may use only", func() { AddFIFO(cross(cur), "a/b", "nope") })
}

func TestSKUAndNameLengthsAreBounded(cur realm, t *testing.T) {
	owner := addr("inv-len")
	openAs(cur, owner)

	atCap := strings.Repeat("S", MaxSKULen)
	overCap := strings.Repeat("S", MaxSKULen+1)
	nameAtCap := strings.Repeat("n", MaxItemNameLen)
	nameOverCap := strings.Repeat("n", MaxItemNameLen+1)

	// The bound is inclusive on both sides, which is the half a test usually
	// misses: a cap asserted only from above passes for an off-by-one that
	// refuses the legal maximum.
	addFIFOAs(cur, owner, atCap, nameAtCap)
	uassert.True(t, HasItem(owner, atCap))

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "sku too long", func() { AddFIFO(cross(cur), overCap, "ok") })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "name too long", func() { AddFIFO(cross(cur), "OK", nameOverCap) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "must not be blank", func() { AddFIFO(cross(cur), "OK", "   ") })

	uassert.Equal(t, 1, ItemCount(owner))
}

func TestTheItemCapIsReachedAndRefusesFailClosed(cur realm, t *testing.T) {
	owner := addr("inv-itemcap")
	openAs(cur, owner)

	for i := 0; i < MaxItemsPerRegister; i++ {
		addFIFOAs(cur, owner, "I"+strconv.Itoa(i), "item "+strconv.Itoa(i))
	}
	uassert.Equal(t, MaxItemsPerRegister, ItemCount(owner))
	left, _ := Capacity(owner)
	uassert.Equal(t, 0, left)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "register is full", func() { AddFIFO(cross(cur), "ONEMORE", "nope") })
	uassert.Equal(t, MaxItemsPerRegister, ItemCount(owner))
	uassert.False(t, HasItem(owner, "ONEMORE"))

	// The existing items still work, so the refusal is a cap and not a wedge.
	receiveAs(cur, owner, "I0", qtyA, costA)
	assertSound(t, owner)
}

func TestRenameChangesTheNameAndNothingElse(cur realm, t *testing.T) {
	owner := addr("inv-rename")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "R", "before")
	receiveAs(cur, owner, "R", qtyA, costA)

	renameAs(cur, owner, "R", "after")
	uassert.Equal(t, "after", ItemName(owner, "R"))
	uassert.Equal(t, "fifo", Method(owner, "R"))
	uassert.Equal(t, qtyA, OnHand(owner, "R"))
	uassert.Equal(t, costA, CostOnHand(owner, "R"))
	uassert.Equal(t, 1, EntryCount(owner), "renaming posts nothing")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "must not be blank", func() { Rename(cross(cur), "R", " ") })
	uassert.Equal(t, "after", ItemName(owner, "R"))

	assertSound(t, owner)
}

func TestAnUnknownSKUIsRefusedEverywhere(cur realm, t *testing.T) {
	owner := addr("inv-unknown")
	openAs(cur, owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "no item", func() { Receive(cross(cur), "GHOST", 1, 1) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "no item", func() { Ship(cross(cur), "GHOST", 1) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "no item", func() { Rename(cross(cur), "GHOST", "x") })

	// The reads take no realm parameter, so their panic never crosses a
	// boundary and only Panics* can see it.
	uassert.PanicsContains(t, cur, "no item", func() { OnHand(owner, "GHOST") })
	uassert.PanicsContains(t, cur, "no item", func() { CostOnHand(owner, "GHOST") })
	uassert.PanicsContains(t, cur, "no item", func() { Method(owner, "GHOST") })
	uassert.PanicsContains(t, cur, "no item", func() { Invariant(owner, "GHOST") })
	uassert.False(t, HasItem(owner, "GHOST"))
}

// ---------------------------------------------------------------------------
// Receive
// ---------------------------------------------------------------------------

func TestReceivePostsInventoryAgainstContributed(cur realm, t *testing.T) {
	owner := addr("inv-recv")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")

	id := receiveAs(cur, owner, "W", qtyA, costA)
	uassert.Equal(t, uint64(1), id, "the first entry's id")
	uassert.Equal(t, 1, EntryCount(owner))

	uassert.Equal(t, costA, InventoryDebit(owner))
	uassert.Equal(t, costA, ContributedCredit(owner))
	uassert.Equal(t, int64(0), COGSDebit(owner), "a receipt is not an expense")

	uassert.Equal(t, qtyA, OnHand(owner, "W"))
	uassert.Equal(t, costA, CostOnHand(owner, "W"))
	uassert.Equal(t, 1, LotCount(owner, "W"))
	uassert.Equal(t, int64(1), Receipts(owner, "W"))

	rq, rc := Received(owner, "W")
	uassert.Equal(t, qtyA, rq)
	uassert.Equal(t, costA, rc)
	cq, cc := Charged(owner, "W")
	uassert.Equal(t, int64(0), cq)
	uassert.Equal(t, int64(0), cc)

	assertSound(t, owner)
}

func TestReceiveRefusesABadQuantityOrCost(cur realm, t *testing.T) {
	owner := addr("inv-recvbad")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "quantity must be positive", func() { Receive(cross(cur), "W", 0, 10) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "quantity must be positive", func() { Receive(cross(cur), "W", -1, 10) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "cost must not be negative", func() { Receive(cross(cur), "W", 10, -1) })

	// Nothing was received and nothing was posted. p/lots validates before it
	// mutates, so this is a genuine fail-closed and not a rollback the unit
	// test cannot provide.
	uassert.Equal(t, int64(0), OnHand(owner, "W"))
	uassert.Equal(t, int64(0), Receipts(owner, "W"))
	uassert.Equal(t, 0, EntryCount(owner))
	assertSound(t, owner)
}

// Free goods: cost 0 is a legal receipt that posts NOTHING, and the identities
// still hold because a zero contribution to the ledger is matched by a zero
// contribution to the walk.
func TestAZeroCostReceiptPostsNothing(cur realm, t *testing.T) {
	owner := addr("inv-free")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "FREE", "samples")

	id := receiveAs(cur, owner, "FREE", 10, 0)
	uassert.Equal(t, uint64(0), id, "no entry was made, so the id is the zero sentinel")
	uassert.Equal(t, 0, EntryCount(owner))

	// The goods ARE on hand — this is a receipt, not a no-op.
	uassert.Equal(t, int64(10), OnHand(owner, "FREE"))
	uassert.Equal(t, int64(0), CostOnHand(owner, "FREE"))
	uassert.Equal(t, int64(1), Receipts(owner, "FREE"))
	uassert.Equal(t, 1, LotCount(owner, "FREE"))

	assertSound(t, owner)

	// And a priced receipt afterwards gets entry id 1, so the skipped post
	// consumed no id.
	id2 := receiveAs(cur, owner, "FREE", 10, 100)
	uassert.Equal(t, uint64(1), id2)
	assertSound(t, owner)
}

func TestTheLotCapIsReachedAndFailsClosed(cur realm, t *testing.T) {
	owner := addr("inv-lotcap")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "MANY", "many lots")

	for i := 0; i < MaxLotsPerItem; i++ {
		receiveAs(cur, owner, "MANY", 1, 1)
	}
	uassert.Equal(t, MaxLotsPerItem, LotCount(owner, "MANY"))
	uassert.Equal(t, 0, LotCapacity(owner, "MANY"))

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "lot cap reached", func() { Receive(cross(cur), "MANY", 1, 1) })
	uassert.Equal(t, MaxLotsPerItem, LotCount(owner, "MANY"))
	uassert.Equal(t, int64(MaxLotsPerItem), Receipts(owner, "MANY"))
	uassert.Equal(t, int64(MaxLotsPerItem), OnHand(owner, "MANY"))
	assertSound(t, owner)

	// Shipping frees a lot, so the cap bounds CONCURRENT lots and not the
	// number of receipts an item may ever take.
	shipAs(cur, owner, "MANY", 1)
	uassert.Equal(t, MaxLotsPerItem-1, LotCount(owner, "MANY"))
	receiveAs(cur, owner, "MANY", 1, 1)
	uassert.Equal(t, MaxLotsPerItem, LotCount(owner, "MANY"))
	uassert.Equal(t, int64(MaxLotsPerItem+1), Receipts(owner, "MANY"),
		"receipts counts the dropped lot too")
	assertSound(t, owner)
}

// A weighted-average item merges every receipt into one lot, so it can never
// reach the lot cap however many receipts it takes.
func TestAWAVGItemNeverReachesTheLotCap(cur realm, t *testing.T) {
	owner := addr("inv-wavgcap")
	openAs(cur, owner)
	addWAVGAs(cur, owner, "BLEND", "blended")

	for i := 0; i < MaxLotsPerItem+5; i++ {
		receiveAs(cur, owner, "BLEND", 1, 2)
	}
	uassert.Equal(t, 1, LotCount(owner, "BLEND"), "always exactly one lot")
	uassert.Equal(t, int64(MaxLotsPerItem+5), Receipts(owner, "BLEND"))
	uassert.Equal(t, int64(MaxLotsPerItem+5), OnHand(owner, "BLEND"))
	uassert.Equal(t, int64(2*(MaxLotsPerItem+5)), CostOnHand(owner, "BLEND"))
	uassert.Equal(t, MaxLotsPerItem-1, LotCapacity(owner, "BLEND"))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// Ship — the derived charge
// ---------------------------------------------------------------------------

// The headline claim: Ship takes a QUANTITY and returns the cost it derived.
// The three methods give three different answers for the same shipment off the
// same two receipts, which is what makes the method a real choice rather than
// a label.
func TestTheThreeMethodsChargeDifferentlyForTheSameShipment(cur realm, t *testing.T) {
	owner := addr("inv-three")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "F", "fifo item")
	addLIFOAs(cur, owner, "L", "lifo item")
	addWAVGAs(cur, owner, "W", "wavg item")

	for _, sku := range []string{"F", "L", "W"} {
		receiveAs(cur, owner, sku, qtyA, costA)
		receiveAs(cur, owner, sku, qtyB, costB)
	}

	uassert.Equal(t, fifoCost, shipAs(cur, owner, "F", shipQty), "FIFO charges the OLD lot")
	uassert.Equal(t, lifoCost, shipAs(cur, owner, "L", shipQty), "LIFO charges the NEW lot")
	uassert.Equal(t, wavgCost, shipAs(cur, owner, "W", shipQty), "WAVG charges the blend")

	// The three are genuinely different numbers, asserted rather than implied
	// by the constants above: a suite in which all three happened to be equal
	// would pass every other assertion here.
	uassert.True(t, fifoCost != lifoCost && lifoCost != wavgCost && fifoCost != wavgCost,
		"the three charges are pairwise different")
	uassert.True(t, fifoCost < wavgCost && wavgCost < lifoCost,
		"the blend lies strictly between the two extremes")

	// Each posted exactly what it returned.
	uassert.Equal(t, fifoCost+lifoCost+wavgCost, COGSDebit(owner))
	assertSound(t, owner)
}

func TestShipPostsCOGSAgainstInventory(cur realm, t *testing.T) {
	owner := addr("inv-ship")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	receiveAs(cur, owner, "W", qtyB, costB)

	charge := shipAs(cur, owner, "W", shipQty)
	uassert.Equal(t, fifoCost, charge)
	uassert.Equal(t, 3, EntryCount(owner), "two receipts and one shipment")

	uassert.Equal(t, costA+costB-fifoCost, InventoryDebit(owner))
	uassert.Equal(t, fifoCost, COGSDebit(owner))
	uassert.Equal(t, costA+costB, ContributedCredit(owner),
		"a shipment does not touch 3900")

	uassert.Equal(t, qtyA+qtyB-shipQty, OnHand(owner, "W"))
	uassert.Equal(t, costA+costB-fifoCost, CostOnHand(owner, "W"))

	cq, cc := Charged(owner, "W")
	uassert.Equal(t, shipQty, cq)
	uassert.Equal(t, fifoCost, cc)

	posted, derived, agrees := Invariant(owner, "W")
	uassert.Equal(t, fifoCost, posted)
	uassert.Equal(t, fifoCost, derived)
	uassert.True(t, agrees)

	assertSound(t, owner)
}

// Shipping more than is on hand is refused, and p/lots fails CLOSED: nothing
// is consumed and nothing is posted.
func TestShipRefusesMoreThanIsOnHand(cur realm, t *testing.T) {
	owner := addr("inv-short")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "exceeds quantity on hand", func() {
		Ship(cross(cur), "W", qtyA+1)
	})

	uassert.Equal(t, qtyA, OnHand(owner, "W"), "nothing was consumed")
	uassert.Equal(t, costA, CostOnHand(owner, "W"))
	uassert.Equal(t, int64(0), COGSDebit(owner), "nothing was posted")
	uassert.Equal(t, 1, EntryCount(owner))
	assertSound(t, owner)

	// Exactly the quantity on hand IS allowed — the boundary is inclusive,
	// and a test that only asserted the refusal would pass for an off-by-one
	// that refused the whole stock.
	uassert.Equal(t, costA, shipAs(cur, owner, "W", qtyA))
	uassert.Equal(t, int64(0), OnHand(owner, "W"))
	uassert.Equal(t, int64(0), CostOnHand(owner, "W"))
	uassert.Equal(t, 0, LotCount(owner, "W"), "the exhausted lot was dropped")
	uassert.Equal(t, int64(1), Receipts(owner, "W"), "but the receipt is still counted")
	assertSound(t, owner)
}

func TestShipRefusesABadQuantity(cur realm, t *testing.T) {
	owner := addr("inv-shipbad")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "quantity must be positive", func() { Ship(cross(cur), "W", 0) })
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "quantity must be positive", func() { Ship(cross(cur), "W", -5) })

	uassert.Equal(t, qtyA, OnHand(owner, "W"))
	uassert.Equal(t, 1, EntryCount(owner))
	assertSound(t, owner)
}

// Shipping an empty item is the short case with nothing on hand at all, which
// is worth its own test because it is the one a caller hits first.
func TestShippingAnEmptyItemIsRefused(cur realm, t *testing.T) {
	owner := addr("inv-empty")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "exceeds quantity on hand", func() { Ship(cross(cur), "W", 1) })
	uassert.Equal(t, 0, EntryCount(owner))
	uassert.Equal(t, int64(0), OnHand(owner, "W"))
	assertSound(t, owner)
}

// Goods that cost nothing to acquire cost nothing to ship, so the post is
// skipped. The quantity still moves, which is the half that would be easy to
// get wrong.
func TestAZeroCostShipmentPostsNothing(cur realm, t *testing.T) {
	owner := addr("inv-freeship")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "FREE", "samples")
	receiveAs(cur, owner, "FREE", 10, 0)

	charge := shipAs(cur, owner, "FREE", 4)
	uassert.Equal(t, int64(0), charge)
	uassert.Equal(t, 0, EntryCount(owner), "nothing was posted at all")

	uassert.Equal(t, int64(6), OnHand(owner, "FREE"), "the quantity still moved")
	cq, cc := Charged(owner, "FREE")
	uassert.Equal(t, int64(4), cq, "the pool counted the shipment")
	uassert.Equal(t, int64(0), cc)
	uassert.Equal(t, int64(0), COGSDebit(owner))

	assertSound(t, owner)
}

// A shipment spanning more than one lot is where a naive implementation drifts.
// The charge is the sum of the per-lot slices and the exhausted lot is dropped.
func TestAShipmentSpansLotsAndDropsTheExhaustedOne(cur realm, t *testing.T) {
	owner := addr("inv-span")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA) // 10 @ unit 10
	receiveAs(cur, owner, "W", qtyB, costB) // 10 @ unit 20

	// 15 units: all of lot A (100) plus 5 of lot B (200*5/10 = 100).
	charge := shipAs(cur, owner, "W", 15)
	uassert.Equal(t, int64(200), charge)
	uassert.Equal(t, 1, LotCount(owner, "W"), "lot A was exhausted and dropped")
	uassert.Equal(t, int64(2), Receipts(owner, "W"), "both receipts are still counted")
	uassert.Equal(t, int64(5), OnHand(owner, "W"))
	uassert.Equal(t, int64(100), CostOnHand(owner, "W"))
	assertSound(t, owner)
}

// Charges TELESCOPE: shipping in pieces costs exactly what shipping the whole
// lot at once costs. This is p/lots' central arithmetic claim, asserted here
// through the realm so that the LEDGER is what agrees, not just the library.
func TestShippingInPiecesCostsTheSameAsShippingAtOnce(cur realm, t *testing.T) {
	piecemeal := addr("inv-tele-a")
	wholesale := addr("inv-tele-b")
	openAs(cur, piecemeal)
	openAs(cur, wholesale)

	for _, o := range []address{piecemeal, wholesale} {
		addFIFOAs(cur, o, "W", "widget")
		receiveAs(cur, o, "W", 7, 10) // a unit cost that does NOT divide
		receiveAs(cur, o, "W", 3, 100)
	}

	var sum int64
	for i := 0; i < 10; i++ {
		sum += shipAs(cur, piecemeal, "W", 1)
	}
	atOnce := shipAs(cur, wholesale, "W", 10)

	uassert.Equal(t, atOnce, sum, "ten shipments of one cost what one of ten costs")
	uassert.Equal(t, int64(110), atOnce, "and both charge the whole cost received")
	uassert.Equal(t, COGSDebit(wholesale), COGSDebit(piecemeal),
		"the two ledgers agree too")
	uassert.Equal(t, int64(0), InventoryDebit(piecemeal), "nothing is left on hand")
	uassert.Equal(t, int64(0), InventoryDebit(wholesale))

	assertSound(t, piecemeal)
	assertSound(t, wholesale)
}

// ---------------------------------------------------------------------------
// The invariants and the cross-foots
// ---------------------------------------------------------------------------

// The three register identities over a long interleaved sequence across
// several items and all three methods. This is the test that would notice a
// posting going to the wrong account or a leg being dropped.
func TestTheIdentitiesHoldOverAnInterleavedSequence(cur realm, t *testing.T) {
	owner := addr("inv-interleave")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "AAA", "fifo")
	addLIFOAs(cur, owner, "BBB", "lifo")
	addWAVGAs(cur, owner, "CCC", "wavg")

	// The expected entry count is DERIVED from the sequence rather than
	// hand-counted. The first version of this test asserted 10 with the prose
	// "seven priced receipts plus three priced shipments"; the truth is six and
	// five. BOTH terms were wrong and they did not cancel — the total was out
	// by one, which is exactly the margin a reader assumes is the realm's
	// off-by-one rather than the test's arithmetic. A receipt's contribution is
	// known at the call site, but a shipment's is NOT: the charge is derived
	// inside the pool from the method and the lot shape, so it is counted from
	// Ship's own return value.
	wantEntries := 0
	recv := func(sku string, qty, cost int64) {
		receiveAs(cur, owner, sku, qty, cost)
		if cost > 0 {
			wantEntries++
		}
	}
	ship := func(sku string, qty int64) {
		if shipAs(cur, owner, sku, qty) > 0 {
			wantEntries++
		}
	}

	recv("AAA", 10, 100)
	recv("BBB", 10, 100)
	assertSound(t, owner)
	recv("CCC", 10, 100)
	ship("AAA", 3)
	assertSound(t, owner)
	recv("AAA", 10, 250)
	recv("BBB", 10, 250)
	recv("CCC", 10, 250)
	assertSound(t, owner)
	ship("BBB", 12)
	ship("CCC", 7)
	ship("AAA", 9)
	assertSound(t, owner)
	recv("CCC", 5, 0) // free goods into a blended pool
	ship("CCC", 1)
	assertSound(t, owner)

	// Spot-check the totals independently of the walk, so the identities are
	// not the only thing asserting them.
	uassert.Equal(t, int64(100+250+100+250+100+250+0), ContributedCredit(owner))
	uassert.Equal(t, wantEntries, EntryCount(owner),
		"one entry per priced receipt and per priced shipment, and none for the free ones")

	// Guard the derivation itself: a `recv`/`ship` pair that never incremented
	// would make the assertion above read 0 == 0. Both classes must have fired,
	// and the free receipt must NOT have.
	uassert.Equal(t, 11, wantEntries, "six priced receipts and five priced shipments")
}

// The quantity identity is NOT implied by the cost identity. A bug that moved
// cost without moving quantity would be invisible to the cost cross-foot
// alone, which is why both are exported.
func TestTheQuantityIdentityIsItsOwnCheck(cur realm, t *testing.T) {
	owner := addr("inv-qty")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", 10, 0) // zero cost, so the COST identity is 0 == 0 + 0
	shipAs(cur, owner, "W", 4)

	recv, charged, onHand, foots := ItemCrossFoot(owner, "W")
	uassert.Equal(t, int64(0), recv)
	uassert.Equal(t, int64(0), charged)
	uassert.Equal(t, int64(0), onHand)
	uassert.True(t, foots, "the cost identity foots trivially on free goods")

	rq, cq, qOnHand, qFoots := ItemCrossFootQty(owner, "W")
	uassert.Equal(t, int64(10), rq)
	uassert.Equal(t, int64(4), cq)
	uassert.Equal(t, int64(6), qOnHand)
	uassert.True(t, qFoots)

	// The point: the cost identity was all-zeros and proved nothing about the
	// quantities, which are non-zero and have to foot on their own.
	uassert.True(t, rq != recv, "the two identities are over different magnitudes here")
}

// The posted counters are maintained independently of the pool, so Invariant
// compares two things. Proven by reaching past the API and breaking ONE of
// them: if the check were a tautology it would still agree.
func TestInvariantComparesTwoIndependentFigures(cur realm, t *testing.T) {
	owner := addr("inv-indep")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	shipAs(cur, owner, "W", shipQty)

	_, _, agrees := Invariant(owner, "W")
	uassert.True(t, agrees)

	// Corrupt the realm's own counter directly — no exported path can do
	// this, which is the point — and the check must notice.
	it := mustItem(mustReg(owner), "W")
	saved := it.postedCOGS
	it.postedCOGS = saved + 1

	posted, derived, nowAgrees := Invariant(owner, "W")
	uassert.False(t, nowAgrees, "the invariant notices a counter that drifted")
	uassert.Equal(t, saved+1, posted)
	uassert.Equal(t, saved, derived)

	it.postedCOGS = saved
	_, _, restored := Invariant(owner, "W")
	uassert.True(t, restored)
	assertSound(t, owner)
}

// The same proof for the register-wide inventory cross-foot: it compares a
// walk of the pools against a ledger balance, and breaking the ledger side
// must make it disagree.
func TestCrossFootInventoryComparesTheWalkAgainstTheLedger(cur realm, t *testing.T) {
	owner := addr("inv-xfoot")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)

	sum, bal, agrees := CrossFootInventory(owner)
	uassert.Equal(t, costA, sum)
	uassert.Equal(t, costA, bal)
	uassert.True(t, agrees)

	// Post a stray entry straight to the book, which no exported entrypoint
	// can do. The walk is unchanged, the balance moves, the check fails.
	mustReg(owner).book.MustPost(1, "stray", []journal.Posting{
		{Account: InventoryCode, Side: journal.Debit, Amount: 7},
		{Account: ContribCode, Side: journal.Credit, Amount: 7},
	})

	sum2, bal2, agrees2 := CrossFootInventory(owner)
	uassert.Equal(t, costA, sum2, "the walk is unchanged")
	uassert.Equal(t, costA+7, bal2, "the ledger moved")
	uassert.False(t, agrees2, "so the cross-foot disagrees")

	// And the contributed cross-foot catches the other leg of the same stray
	// entry, which is why there are three checks and not one.
	_, _, contribAgrees := CrossFootContributed(owner)
	uassert.False(t, contribAgrees)

	// The book still balances and still re-derives: a stray-but-balanced
	// entry is invisible to journal's own checks, and visible only to this
	// realm's. That is exactly what the cross-foots are FOR.
	uassert.True(t, IsBalanced(owner))
	_, _, rederives := Rederive(owner)
	uassert.True(t, rederives)

	inv, _, contrib, offsets := CrossFoot(owner)
	uassert.False(t, inv)
	uassert.False(t, contrib)
	uassert.True(t, offsets, "the equation still offsets, which is the point")
}

// CrossFoot returns four separate bools and no aggregate, so a reader cannot
// quote one word over four checks. Asserted on a register where they are all
// true, and on the broken one above they are not all equal — which is what
// makes the separation load-bearing rather than stylistic.
func TestCrossFootReportsFourSeparateVerdicts(cur realm, t *testing.T) {
	owner := addr("inv-four")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	shipAs(cur, owner, "W", shipQty)

	inv, cogs, contrib, offsets := CrossFoot(owner)
	uassert.True(t, inv)
	uassert.True(t, cogs)
	uassert.True(t, contrib)
	uassert.True(t, offsets)

	// Each has a companion that returns the figures behind it.
	s1, b1, a1 := CrossFootInventory(owner)
	uassert.Equal(t, costA-fifoCost, s1)
	uassert.Equal(t, costA-fifoCost, b1)
	uassert.Equal(t, inv, a1)

	s2, b2, a2 := CrossFootCOGS(owner)
	uassert.Equal(t, fifoCost, s2)
	uassert.Equal(t, fifoCost, b2)
	uassert.Equal(t, cogs, a2)

	s3, b3, a3 := CrossFootContributed(owner)
	uassert.Equal(t, costA, s3)
	uassert.Equal(t, costA, b3)
	uassert.Equal(t, contrib, a3)
}

func TestTheEquationOffsetsOnAnEmptyRegisterAndAfterEveryPosting(cur realm, t *testing.T) {
	owner := addr("inv-eq")
	openAs(cur, owner)

	// THE SIGN IS THE TRAP, and this test was red on it first. journal's
	// AccountingEquation partitions RAW DELTAS — debits minus credits, per
	// account — by kind, so the credit-normal subtotal comes back NEGATIVE and
	// "offsets" means dn + cn == 0, not dn == cn. Written as `cn == costA` the
	// assertion read -100 against 100. A reader who expects the textbook
	// "assets = liabilities + equity", both sides positive, gets the magnitude
	// right and the sign wrong, and the realm's own Equation doc now says so.
	dn, cn, offsets := Equation(owner)
	uassert.Equal(t, int64(0), dn)
	uassert.Equal(t, int64(0), cn)
	uassert.True(t, offsets, "0 = 0 on an empty register")

	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	dn, cn, offsets = Equation(owner)
	uassert.Equal(t, costA, dn, "1300 debit-normal, +cost")
	uassert.Equal(t, -costA, cn, "3900 credit-normal, raw delta NEGATIVE")
	uassert.True(t, offsets)

	shipAs(cur, owner, "W", shipQty)
	dn, cn, offsets = Equation(owner)
	uassert.Equal(t, costA, dn, "1300 fell and 5000 rose by the same charge")
	uassert.Equal(t, -costA, cn, "the credit side did not move at all")
	uassert.True(t, offsets)
	assertSound(t, owner)

	// The two are not the same assertion: dn is unchanged by the shipment
	// because 1300's fall and 5000's rise are both inside the debit-normal
	// bucket. A realm that posted COGS to a credit-normal account would still
	// offset and would move BOTH subtotals, so the pair above is what pins the
	// chart's kinds and `offsets` alone is not — journal's own obligation 7.
	uassert.Equal(t, InventoryDebit(owner)+COGSDebit(owner), dn,
		"the debit-normal subtotal is exactly 1300 plus 5000")
	uassert.Equal(t, -ContributedCredit(owner), cn,
		"the credit-normal subtotal is 3900 negated")
}

// ---------------------------------------------------------------------------
// Reads
// ---------------------------------------------------------------------------

// The enumerator exists because its absence is a known defect in r/books: a
// third party cannot verify per-item invariants it cannot discover.
func TestSKUsEnumeratesInKeyOrderWithPaging(cur realm, t *testing.T) {
	owner := addr("inv-skus")
	openAs(cur, owner)
	for _, sku := range []string{"C", "A", "B", "E", "D"} {
		addFIFOAs(cur, owner, sku, "item "+sku)
	}

	all := SKUs(owner, "", MaxItemsPerRegister)
	uassert.Equal(t, 5, len(all))
	uassert.Equal(t, "A,B,C,D,E", strings.Join(all, ","), "key order, not insertion order")

	uassert.Equal(t, "A,B", strings.Join(SKUs(owner, "", 2), ","), "limit applies")
	uassert.Equal(t, "C,D,E", strings.Join(SKUs(owner, "C", 10), ","), "from is inclusive")
	uassert.Equal(t, "D,E", strings.Join(SKUs(owner, "CZ", 10), ","),
		"from need not be an existing key")
	uassert.Equal(t, 0, len(SKUs(owner, "Z", 10)), "past the end is empty")

	// A non-positive limit returns NOTHING rather than everything, which is
	// the fail-closed reading: a caller who computed a limit of zero asked
	// for zero.
	uassert.Equal(t, 0, len(SKUs(owner, "", 0)))
	uassert.Equal(t, 0, len(SKUs(owner, "", -1)))

	// An over-large limit is clamped to the item cap rather than refused, so
	// a caller may always page the whole register.
	uassert.Equal(t, 5, len(SKUs(owner, "", MaxItemsPerRegister*10)))
}

func TestLotAtReportsEachLotAndRefusesOutOfRange(cur realm, t *testing.T) {
	owner := addr("inv-lotat")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	receiveAs(cur, owner, "W", qtyB, costB)
	shipAs(cur, owner, "W", 4) // part of lot 0

	q, c, consumed, remaining, remainingCost, ok := LotAt(owner, "W", 0)
	uassert.True(t, ok)
	uassert.Equal(t, qtyA, q)
	uassert.Equal(t, costA, c)
	uassert.Equal(t, int64(4), consumed)
	uassert.Equal(t, int64(6), remaining)
	uassert.Equal(t, int64(60), remainingCost)

	q, c, consumed, remaining, remainingCost, ok = LotAt(owner, "W", 1)
	uassert.True(t, ok)
	uassert.Equal(t, qtyB, q)
	uassert.Equal(t, costB, c)
	uassert.Equal(t, int64(0), consumed)
	uassert.Equal(t, qtyB, remaining)
	uassert.Equal(t, costB, remainingCost)

	// Out of range returns ok=false and zeros rather than panicking, matching
	// p/lots' own Lot(i).
	_, _, _, _, _, ok = LotAt(owner, "W", 2)
	uassert.False(t, ok)
	_, _, _, _, _, ok = LotAt(owner, "W", -1)
	uassert.False(t, ok)

	// The remaining costs sum to the carrying value, which is the per-lot
	// restatement of CostOnHand.
	uassert.Equal(t, int64(60+200), CostOnHand(owner, "W"))
}

func TestCapacityReadsCountDown(cur realm, t *testing.T) {
	owner := addr("inv-cap")
	openAs(cur, owner)

	items, entries := Capacity(owner)
	uassert.Equal(t, MaxItemsPerRegister, items)
	uassert.Equal(t, MaxEntriesPerRegister, entries)

	addFIFOAs(cur, owner, "W", "widget")
	uassert.Equal(t, MaxLotsPerItem, LotCapacity(owner, "W"))

	receiveAs(cur, owner, "W", qtyA, costA)
	items, entries = Capacity(owner)
	uassert.Equal(t, MaxItemsPerRegister-1, items)
	uassert.Equal(t, MaxEntriesPerRegister-1, entries)
	uassert.Equal(t, MaxLotsPerItem-1, LotCapacity(owner, "W"))

	// A free receipt consumes a LOT but no ENTRY, which is the one place the
	// two capacities move independently.
	receiveAs(cur, owner, "W", 1, 0)
	_, entries = Capacity(owner)
	uassert.Equal(t, MaxEntriesPerRegister-1, entries, "no entry was posted")
	uassert.Equal(t, MaxLotsPerItem-2, LotCapacity(owner, "W"), "but a lot was taken")
}

func TestTheLedgerReadsAgreeWithEachOther(cur realm, t *testing.T) {
	owner := addr("inv-reads")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)
	shipAs(cur, owner, "W", shipQty)

	// Balance is normal-direction, so all three read non-negative. 3900 being
	// credit-normal is the one that would read negative under a raw delta.
	b1, _ := Balance(owner, InventoryCode)
	b2, _ := Balance(owner, COGSCode)
	b3, _ := Balance(owner, ContribCode)
	uassert.Equal(t, InventoryDebit(owner), b1)
	uassert.Equal(t, COGSDebit(owner), b2)
	uassert.Equal(t, ContributedCredit(owner), b3)
	uassert.True(t, b1 >= 0 && b2 >= 0 && b3 >= 0, "all three accounts are normal")

	r1, _ := RawBalance(owner, InventoryCode)
	r3, _ := RawBalance(owner, ContribCode)
	uassert.Equal(t, b1, r1, "a debit-normal account's raw delta is its balance")
	uassert.Equal(t, -b3, r3, "a credit-normal account's is its negation")

	// The raw deltas sum to exactly zero in a balanced book.
	r2, _ := RawBalance(owner, COGSCode)
	uassert.Equal(t, int64(0), r1+r2+r3)

	k1, ok := AccountKind(owner, InventoryCode)
	uassert.True(t, ok)
	uassert.Equal(t, "asset", k1)
	_, ok = AccountKind(owner, "9999")
	uassert.False(t, ok)
	_, ok = RawBalance(owner, "9999")
	uassert.False(t, ok)

	d, c := Totals(owner)
	uassert.Equal(t, d, c, "totals agree in a balanced book")
	uassert.Equal(t, costA+fifoCost, d)
}

func TestItemReadsRefuseAMissingRegister(cur realm, t *testing.T) {
	ghost := addr("inv-ghostreg")

	uassert.False(t, HasRegister(ghost))
	uassert.False(t, HasItem(ghost, "W"), "HasItem is total and answers false")

	// Everything else is a hard read and panics, which is the house choice:
	// a zero would read as a fact.
	uassert.PanicsContains(t, cur, "no register", func() { ItemCount(ghost) })
	uassert.PanicsContains(t, cur, "no register", func() { OpenedAt(ghost) })
	uassert.PanicsContains(t, cur, "no register", func() { InventoryDebit(ghost) })
	uassert.PanicsContains(t, cur, "no register", func() { SKUs(ghost, "", 10) })
	uassert.PanicsContains(t, cur, "no register", func() { Rederive(ghost) })
	uassert.PanicsContains(t, cur, "no register", func() { CrossFoot(ghost) })
}

func TestHeightAndOpenedAtAreReported(cur realm, t *testing.T) {
	owner := addr("inv-height")
	openAs(cur, owner)

	h := Height()
	uassert.Equal(t, h, OpenedAt(owner), "the register was opened at this height")
	addFIFOAs(cur, owner, "W", "widget")
	uassert.Equal(t, h, AddedAt(owner, "W"))
	uassert.True(t, Height() >= h, "height does not go backwards")
}

// ---------------------------------------------------------------------------
// Coins
// ---------------------------------------------------------------------------

// This realm holds no coins and has no withdrawal path, so an accepted coin
// would be stranded permanently. Every mutating entrypoint refuses one.
func TestEveryEntrypointRefusesCoins(cur realm, t *testing.T) {
	owner := addr("inv-coins")
	fresh := addr("inv-coins2")
	coins := chain.NewCoins(chain.NewCoin("ugnot", 1))

	// OpenRegister first, on an address with no register, so the refusal
	// cannot be the missing-register one.
	testing.SetRealm(testing.NewUserRealm(fresh))
	testing.SetOriginSend(coins)
	uassert.AbortsContains(t, cur, "send none", func() { OpenRegister(cross(cur)) })
	testing.SetOriginSend(nil)
	uassert.False(t, HasRegister(fresh))

	openAs(cur, owner)
	addFIFOAs(cur, owner, "W", "widget")
	receiveAs(cur, owner, "W", qtyA, costA)

	for _, c := range []struct {
		name string
		call func()
	}{
		{"AddFIFO", func() { AddFIFO(cross(cur), "N1", "nope") }},
		{"AddLIFO", func() { AddLIFO(cross(cur), "N2", "nope") }},
		{"AddWAVG", func() { AddWAVG(cross(cur), "N3", "nope") }},
		{"Receive", func() { Receive(cross(cur), "W", 1, 1) }},
		{"Ship", func() { Ship(cross(cur), "W", 1) }},
		{"Rename", func() { Rename(cross(cur), "W", "nope") }},
	} {
		testing.SetRealm(testing.NewUserRealm(owner))
		testing.SetOriginSend(coins)
		uassert.AbortsContains(t, cur, "send none", c.call)
		testing.SetOriginSend(nil)
	}

	// Nothing was added, received, shipped or renamed by any of the six
	// refusals. refuseCoins runs before this realm writes anything, so this
	// is a genuine fail-closed and not a rollback the unit test cannot give.
	uassert.Equal(t, 1, ItemCount(owner))
	uassert.Equal(t, "widget", ItemName(owner, "W"))
	uassert.Equal(t, qtyA, OnHand(owner, "W"))
	uassert.Equal(t, int64(0), COGSDebit(owner))
	uassert.Equal(t, 1, EntryCount(owner))

	// With the envelope cleared the same calls work, which is what proves the
	// refusals above were the guard and not a leaked harness envelope.
	uassert.Equal(t, int64(10), shipAs(cur, owner, "W", 1))
	assertSound(t, owner)
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

func TestRenderIndexStatesTheChartTheBoundsAndThePlug(cur realm, t *testing.T) {
	owner := addr("inv-render-ix")
	openAs(cur, owner)

	out := Render("")
	uassert.True(t, strings.Contains(out, "# inventory"), "has a title")
	for _, want := range []string{
		InventoryCode, COGSCode, ContribCode,
		InventoryName, COGSName, ContribName,
		"derived", "plug", "no write-off", "Case is significant",
		"AddFIFO", "AddLIFO", "AddWAVG",
		"weighted-average",
	} {
		uassert.True(t, strings.Contains(out, want), "index mentions "+want)
	}

	// The bounds are PRINTED from the constants rather than restated in
	// prose, so a reader of the page cannot be told a stale number.
	uassert.True(t, strings.Contains(out, strconv.Itoa(MaxItemsPerRegister)))
	uassert.True(t, strings.Contains(out, strconv.Itoa(MaxLotsPerItem)))
	uassert.True(t, strings.Contains(out, strconv.Itoa(MaxEntriesPerRegister)))

	// "/" and "" are the same page.
	uassert.Equal(t, out, Render("/"))
}

func TestRenderRegisterAndItemPages(cur realm, t *testing.T) {
	owner := addr("inv-render-reg")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "WIDGET-1", "a widget")
	receiveAs(cur, owner, "WIDGET-1", qtyA, costA)
	receiveAs(cur, owner, "WIDGET-1", qtyB, costB)
	shipAs(cur, owner, "WIDGET-1", shipQty)

	// EVERY assertion below carries a message. A bare uassert.True that fails
	// prints "should be true" and nothing else, so a suite of them over one
	// rendered string reports that SOMETHING is missing without naming what —
	// which is how this test's first red run cost two reads before the string
	// was dumped. The message IS the finding.
	//
	// THE SKU IS ESCAPED IN EVERY DISPLAY POSITION AND RAW IN THE LINK TARGET,
	// and the difference is why "WIDGET-1" is not a safe thing to grep for.
	// sanitize.InlineText escapes `-`, so the label reads `WIDGET\-1` in the
	// markdown source — which gnoweb renders as WIDGET-1, so the OUTPUT is
	// right and only a byte-level Contains sees the backslash. The link
	// TARGET carries the raw sku, because a URL path is not a markdown
	// display slot and checkSKU's charset already forbids every byte that
	// could break out of one.
	//
	// That distinction is the lesson rather than a footnote: the register-page
	// assertion `Contains(reg, "WIDGET-1")` was GREEN before this comment
	// existed, and it was green because it matched the LINK TARGET while
	// claiming to assert the displayed sku. A case passing for a reason
	// unrelated to what it names is the defect class this project keeps
	// finding; here both halves are now pinned separately and neither can
	// stand in for the other.
	const skuRaw = "WIDGET-1"
	const skuShown = `WIDGET\-1`

	reg := Render(owner.String())
	uassert.True(t, strings.Contains(reg, "Register of"), "register heading")
	uassert.True(t, strings.Contains(reg, "["+skuShown+"]("),
		"the sku's LABEL, escaped, as link text")
	uassert.True(t, strings.Contains(reg, "/"+skuRaw+")"),
		"the sku's raw bytes in the link TARGET")
	uassert.True(t, strings.Contains(reg, "a widget"), "the item name")
	uassert.True(t, strings.Contains(reg, "Cross-foot"), "the cross-foot section")
	uassert.True(t, strings.Contains(reg, "fifo"), "the costing method")
	// The cross-foot section shows both sides and the verdict.
	uassert.True(t, strings.Contains(reg, strconv.FormatInt(costA+costB-fifoCost, 10)),
		"cost on hand appears as a figure")
	uassert.True(t, strings.Contains(reg, "| **yes** |"), "the cross-foot verdict")
	// A leading slash is tolerated.
	uassert.Equal(t, reg, Render("/"+owner.String()))

	// The ROUTE still takes the raw sku: the escape is a display concern and
	// must not have leaked into the key.
	item := Render(owner.String() + "/" + skuRaw)
	uassert.True(t, strings.Contains(item, "# "+skuShown+" — a widget"),
		"the item heading, sku escaped")
	uassert.False(t, strings.Contains(item, "# "+skuRaw+" "),
		"the unescaped sku is NOT what reaches the heading")
	uassert.True(t, strings.Contains(item, "Live lots"), "the lot table")
	uassert.True(t, strings.Contains(item, "costing method"), "the method is named")
	uassert.True(t, strings.Contains(item, "posted vs derived"), "the invariant section")
	uassert.True(t, strings.Contains(item, strconv.FormatInt(fifoCost, 10)),
		"the charge appears as a figure")
	uassert.False(t, strings.Contains(item, "Register of"), "the item page is not the register page")
}

func TestRenderAnswersForAMissingRegisterOrItem(cur realm, t *testing.T) {
	owner := addr("inv-render-404")
	ghost := addr("inv-render-ghost")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "REAL", "real item")

	// A missing register renders a page rather than panicking: Render is a
	// public read reached by a URL, and a panic there is a broken site.
	out := Render(ghost.String())
	uassert.True(t, strings.Contains(out, "No register"))
	out = Render(ghost.String() + "/ANY")
	uassert.True(t, strings.Contains(out, "No register"))

	out = Render(owner.String() + "/MISSING")
	uassert.True(t, strings.Contains(out, "No item"))
	uassert.True(t, strings.Contains(out, "MISSING"))

	// An item with no lots on hand says so rather than rendering an empty
	// table.
	out = Render(owner.String() + "/REAL")
	uassert.True(t, strings.Contains(out, "No lots on hand"))

	// An empty register says so too.
	empty := addr("inv-render-empty")
	openAs(cur, empty)
	out = Render(empty.String())
	uassert.True(t, strings.Contains(out, "None added yet"))
}

// A caller-supplied name reaches Render, so it is escaped. The SKU cannot
// carry an injection at all because the charset refuses one — which is why the
// charset is checked on the way in rather than escaped at each use site.
func TestRenderEscapesACallerSuppliedName(cur realm, t *testing.T) {
	owner := addr("inv-render-xss")
	openAs(cur, owner)
	addFIFOAs(cur, owner, "EVIL", "a|b [x](y) <b>z</b>")
	receiveAs(cur, owner, "EVIL", qtyA, costA)

	out := Render(owner.String())
	uassert.False(t, strings.Contains(out, "a|b"), "the pipe would forge a column")

	item := Render(owner.String() + "/EVIL")
	uassert.False(t, strings.Contains(item, "a|b"))

	// And the row is still there — escaping is not dropping.
	uassert.True(t, strings.Contains(out, "EVIL"))
}

func TestRenderCapsTheItemAndLotTables(cur realm, t *testing.T) {
	owner := addr("inv-render-cap")
	openAs(cur, owner)

	for i := 0; i < RenderItemLimit+3; i++ {
		// Two digits so key order and the loop order agree, which keeps the
		// assertion below about COUNTS rather than about ordering.
		addFIFOAs(cur, owner, "K"+strconv.Itoa(10+i), "item")
	}
	out := Render(owner.String())
	uassert.True(t, strings.Contains(out, "Showing "+strconv.Itoa(RenderItemLimit)+" of "+
		strconv.Itoa(RenderItemLimit+3)), "the item table declares its truncation")

	for i := 0; i < RenderLotLimit+2; i++ {
		receiveAs(cur, owner, "K10", 1, 1)
	}
	item := Render(owner.String() + "/K10")
	uassert.True(t, strings.Contains(item, "Showing "+strconv.Itoa(RenderLotLimit)+" of "+
		strconv.Itoa(RenderLotLimit+2)), "the lot table declares its truncation")

	assertSound(t, owner)
}

// A blank name cannot be created, so the dash case in cell() is reachable only
// through the SKU column of a register whose item was renamed past validation
// — which is impossible. It is asserted directly on the helper instead, so the
// branch is covered without pretending the realm can reach it.
func TestCellRendersABlankAsADash(t *testing.T) {
	uassert.Equal(t, "—", cell(""))
	uassert.Equal(t, "—", cell("   "))
	uassert.Equal(t, "ok", cell("ok"))
}

func TestYesNo(t *testing.T) {
	uassert.Equal(t, "yes", yesno(true))
	uassert.Equal(t, "no", yesno(false))
}

// ---------------------------------------------------------------------------
// Everything below was added to close gaps the mutation sweep found
// (tools/test_inventory_sabotage.sh). Each one names the sabotage it answers,
// because a test whose purpose is to catch a particular substitution is worth
// nothing once a reader can no longer tell which.
// ---------------------------------------------------------------------------

// A REALM caller owns its own register, keyed on the realm's address and not
// on the EOA that originated the transaction.
//
// This is the one test here that distinguishes cur.Previous().Address() from
// unsafe.OriginCaller(). Every other test calls in as an EOA, where the two
// are the same address, so the sabotage swapping one for the other went
// UNCAUGHT on the first sweep — a Class-2 caller-identity substitution that
// 51 passing tests could not see. The two addresses differ here by
// construction, which is what gives the assertions teeth. Precedent and the
// same finding: r/assets' TestARealmCallerOwnsItsOwnRegister.
func TestARealmCallerOwnsItsOwnRegister(cur realm, t *testing.T) {
	const callerPath = "gno.land/r/invtest/caller"
	const sku = "XR"
	callerAddr := chain.PackageAddress(callerPath)
	origin := addr("inv-realm-origin")

	// Stage the EOA first so the transaction's ORIGIN is an address that is
	// not the calling realm, then cross in from the realm. SetRealm only
	// rewrites OriginCaller for a USER realm (PkgPath() == ""), which is
	// exactly what makes this two-call staging work.
	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	OpenRegister(cross(cur))

	uassert.True(t, HasRegister(callerAddr), "the calling realm holds the register")
	uassert.False(t, HasRegister(origin), "the transaction's origin does not")

	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	AddFIFO(cross(cur), sku, "realm-owned item")

	testing.SetRealm(testing.NewUserRealm(origin))
	testing.SetRealm(testing.NewCodeRealm(callerPath))
	id := Receive(cross(cur), sku, qtyA, costA)
	uassert.True(t, id > 0, "the receipt posted into the realm's own book")

	uassert.Equal(t, 1, ItemCount(callerAddr))
	assertSound(t, callerAddr)

	// And the origin EOA cannot reach it: it has no register of its own, so
	// the refusal names the missing register rather than a permission.
	testing.SetRealm(testing.NewUserRealm(origin))
	uassert.AbortsContains(t, cur, "call OpenRegister first", func() {
		Receive(cross(cur), sku, qtyA, costA)
	})
	uassert.Equal(t, 1, ItemCount(callerAddr))
}

// The three kinds, read back off a register OpenRegister actually built.
//
// TestChartPreconditions asserts the same three kinds, but on a book the TEST
// opens — so it cannot see a wrong kind in OpenRegister's own MustOpen calls.
// Three sabotages exploited exactly that gap: 5000 opened as an asset, and
// 3900 opened as revenue or as a liability, all three invisible to every
// assertion in this suite until this test existed.
func TestTheChartsKindsAreReadableFromAnOpenedRegister(cur realm, t *testing.T) {
	owner := addr("inv-kinds")
	openAs(cur, owner)

	k, ok := AccountKind(owner, InventoryCode)
	uassert.True(t, ok, "the register has "+InventoryCode)
	uassert.Equal(t, "asset", k)

	k, ok = AccountKind(owner, COGSCode)
	uassert.True(t, ok, "the register has "+COGSCode)
	uassert.Equal(t, "expense", k)

	k, ok = AccountKind(owner, ContribCode)
	uassert.True(t, ok, "the register has "+ContribCode)
	uassert.Equal(t, "equity", k)

	_, ok = AccountKind(owner, "9999")
	uassert.False(t, ok, "a code that was never opened does not exist")
}

// The package doc says an account's LEADING DIGIT fixes its kind, and
// TestChartPreconditions proves journal does not enforce that. So the
// convention is this realm's own to keep, and what is asserted here is the
// RELATION between each code and its kind — never the three literals. A test
// restating "1300", "5000" and "3900" would be a copy of the declaration: it
// would pass if a code and its kind were changed together, and it would pin a
// policy figure that is allowed to change. Both sabotages this answers moved a
// code WITHOUT moving its kind ("2300" as an asset, "4900" as equity), which
// is precisely what a relation can see and a literal cannot.
func TestEachCodesLeadingDigitAgreesWithItsKind(cur realm, t *testing.T) {
	owner := addr("inv-series")
	openAs(cur, owner)

	kindOfSeries := func(leading byte) string {
		switch leading {
		case '1':
			return "asset"
		case '2':
			return "liability"
		case '3':
			return "equity"
		case '4':
			return "revenue"
		case '5':
			return "expense"
		}
		return ""
	}

	for _, code := range []string{InventoryCode, COGSCode, ContribCode} {
		k, ok := AccountKind(owner, code)
		uassert.True(t, ok, "the register has "+code)

		want := kindOfSeries(code[0])
		uassert.NotEqual(t, "", want,
			"the leading digit of "+code+" names a series this convention covers")
		uassert.Equal(t, want, k, "the leading digit of "+code+" fixes its kind")
	}
}

// The book OpenRegister builds carries the register's declared bounds.
//
// This is not implied by TestCapacityReadsCountDown, and the reason is worth
// recording: Capacity derives entriesLeft from the CONSTANT
// (MaxEntriesPerRegister - book.EntryCount()) and never asks the book what its
// own cap is. So a register built with the wrong entry cap reads perfectly
// consistent through Capacity while the real refusal point is somewhere else
// entirely. The sabotage passing MaxEntriesPerRegister+1 to journal.MustNew
// was invisible for exactly that reason.
func TestTheRegistersBookCarriesTheDeclaredBounds(cur realm, t *testing.T) {
	owner := addr("inv-bounds")
	openAs(cur, owner)
	b := mustReg(owner).book

	uassert.Equal(t, MaxEntriesPerRegister, b.MaxEntries(),
		"the book's own entry cap is the declared one")

	// The chart cap is asserted by BEHAVIOUR rather than against the literal
	// 3: the book is sized to the chart exactly, so a fourth open is refused
	// by the cap and not by anything else. Open leaves the book unmodified on
	// error, so this is safe to run against a live register.
	uassert.Equal(t, b.MaxAccounts(), b.AccountCount(),
		"the chart fills its book exactly")
	uassert.ErrorIs(t, b.Open("6000", "Not a real account", journal.Expense),
		journal.ErrChartFull, "so there is no room for a fourth account")

	// And Capacity agrees with the book it is reporting on — which is a
	// coincidence of the two figures being equal, not something Capacity
	// checks. See the comment above.
	_, entriesLeft := Capacity(owner)
	uassert.Equal(t, b.MaxEntries()-b.EntryCount(), entriesLeft)
}

// The not-found pages echo what they were asked about, so both echoes are
// escaped — and both are genuinely reachable, which the existing escaping test
// could not reach.
//
// Render casts a path segment straight to `address` with NO validation, so an
// address that reaches renderRegister need not be a real one. An address that
// HAS a register always is, which is why the escaping on the populated pages
// is defence against a state this realm cannot hold (recorded as a non-case in
// the sweep) while the escaping on these two pages defends a live path.
//
// The probe deliberately avoids `|`. sanitize.InlineText does not escape a
// pipe — TableCell does — so a probe built from one would read as unescaped
// output on a correctly-escaped page and prove nothing.
func TestTheNotFoundPagesEscapeWhatTheyEchoBack(cur realm, t *testing.T) {
	owner := addr("inv-escape-404")
	openAs(cur, owner)

	const bad = "a[x](y)*b"
	escaped := sanitize.InlineText(bad)
	uassert.NotEqual(t, bad, escaped,
		"the probe is escapable, or every assertion below is vacuous")

	out := Render(bad)
	uassert.True(t, strings.Contains(out, "No register"))
	uassert.True(t, strings.Contains(out, escaped), "the echoed address is escaped")
	uassert.False(t, strings.Contains(out, bad), "and the raw form is not present")

	// A read does not charset-check the sku — only the ADD path does — so a
	// hostile sku reaches renderItem's missing-item page.
	out = Render(owner.String() + "/" + bad)
	uassert.True(t, strings.Contains(out, "No item"))
	uassert.True(t, strings.Contains(out, escaped), "the echoed sku is escaped")
	uassert.False(t, strings.Contains(out, bad))

	// And mustItem's panic text, which any item read hands back to a caller.
	// A panic message is markdown in the caller's error display just as much
	// as a page is.
	uassert.PanicsContains(t, cur, "no item "+escaped, func() { OnHand(owner, bad) })
}

// The index reports the LIVE register count. Asserted as a delta, per the
// harness note: regCount is global and monotone, so an absolute assertion
// would pass today and break the moment a test is added above this one.
func TestTheIndexReportsTheRegisterCount(cur realm, t *testing.T) {
	before := Registers()
	uassert.True(t, before > 0,
		"registers have been opened by now, so a hard-coded zero would differ")

	out := Render("")
	uassert.True(t, strings.Contains(out, "registers opened: **"+strconv.Itoa(before)+"**"),
		"the index reports the count it holds")

	openAs(cur, addr("inv-index-count"))
	out = Render("")
	uassert.True(t, strings.Contains(out, "registers opened: **"+strconv.Itoa(before+1)+"**"),
		"and the figure moves when a register is opened")
}

// ---------------------------------------------------------------------------
// The forged-divergence fixture
// ---------------------------------------------------------------------------

// Every posted-vs-derived and register-wide cross-foot in this realm is
// UNFALSIFIABLE through the public API, and that is a property of the design
// rather than a gap in the tests: this realm exposes no general posting
// entrypoint, so it is its book's only writer and the two sides cannot be made
// to disagree from outside. A check that cannot fail is indistinguishable from
// a check that is not there — and these are all FREE reads a third party is
// invited to rely on, so the distinction matters more here than usual.
//
// This test is a SAME-PACKAGE test, so it can do what no caller can: write
// into the book directly and move the realm's own counters. It forges two
// different divergences and asserts each check notices.
//
// The owner here is deliberately corrupted for the rest of the run and
// assertSound must never be called on it again after the forgery begins.
//
// What this answers in the sweep: InvariantReceipts reporting agreement
// unconditionally and comparing the posted figure against itself,
// CrossFootCOGS reporting agreement unconditionally, CrossFoot's cogs verdict
// hard-coded true, and two of the four renderRegister ok-column sabotages.
func TestAForgedDivergenceIsReportedByEveryCheckThatCanSeeIt(cur realm, t *testing.T) {
	owner := addr("inv-forged")
	const sku = "FORGE"
	const fudge = int64(7)

	openAs(cur, owner)
	addFIFOAs(cur, owner, sku, "forged item")
	receiveAs(cur, owner, sku, qtyA, costA)
	charge := shipAs(cur, owner, sku, shipQty)
	uassert.Equal(t, fifoCost, charge)

	// Sound BEFORE the forgery, so what follows is the forgery's effect and
	// not an accident of the fixture.
	assertSound(t, owner)
	soundRow := itemRow(t, owner, sku)
	uassert.True(t, strings.HasSuffix(soundRow, "| yes |"),
		"the ok column reads yes on a sound item, or the assertion below is vacuous: "+soundRow)

	r := mustReg(owner)
	it := mustItem(r, sku)

	// --- Forgery 1: the realm's counters move and the pool does not. ------
	//
	// This is the shape of the bug Invariant exists to catch: the realm
	// posting an amount its own lots do not imply.
	it.postedCOGS += fudge
	it.postedRecv += fudge

	_, _, agrees := Invariant(owner, sku)
	uassert.False(t, agrees, "posted COGS no longer equals the pool's charge")
	_, _, ragrees := InvariantReceipts(owner, sku)
	uassert.False(t, ragrees, "posted receipts no longer equal the pool's receipts")

	// The item row's ok column follows the same comparison.
	forgedRow := itemRow(t, owner, sku)
	uassert.True(t, strings.HasSuffix(forgedRow, "| no |"),
		"the ok column reports the divergence: "+forgedRow)

	// p/lots' own identities are untouched: they are internal to the pool and
	// know nothing about what this realm posted. That is exactly why Invariant
	// compares two things rather than restating one.
	_, _, _, foots := ItemCrossFoot(owner, sku)
	uassert.True(t, foots, "the pool still foots against itself")

	// --- Forgery 2: a BALANCED posting with no pool counterpart. ----------
	//
	// Balanced, so the book stays sound by its own lights. That is the point:
	// the register-wide cross-foots are not implied by IsBalanced, and this
	// fixture is the proof rather than the claim.
	r.book.MustPost(Height(), "forged", []journal.Posting{
		{Account: COGSCode, Side: journal.Debit, Amount: fudge},
		{Account: InventoryCode, Side: journal.Credit, Amount: fudge},
	})

	_, _, cogsAgrees := CrossFootCOGS(owner)
	uassert.False(t, cogsAgrees, "5000 no longer agrees with the sum over items")
	_, _, invAgrees := CrossFootInventory(owner)
	uassert.False(t, invAgrees, "nor does 1300, which the same entry credited")
	_, _, contribAgrees := CrossFootContributed(owner)
	uassert.True(t, contribAgrees,
		"3900 was not touched, so it still agrees — the three are separate checks")

	inv, cogs, contrib, offsets := CrossFoot(owner)
	uassert.False(t, inv)
	uassert.False(t, cogs)
	uassert.True(t, contrib)

	// And the three BOOK-level checks are blind to it. This is a finding, not
	// a shortcoming of the fixture: journal refuses an unbalanced posting, so
	// within this realm Equation, IsBalanced and Rederive are constants, and
	// no amount of forging here can make one of them false. They are
	// falsifiable only where their terms live — p/journal's own sabotage
	// harness covers all three. A reader who quotes "the book balances" as
	// evidence that this register is sound is quoting the wrong check, and
	// these three assertions are what says so.
	uassert.True(t, offsets, "the accounting equation still offsets over a balanced forgery")
	uassert.True(t, IsBalanced(owner), "and the book still balances")
	_, _, rederives := Rederive(owner)
	uassert.True(t, rederives, "and it still re-derives from its own journal")

	// Totals are equal in any book journal will accept, which is why a
	// sabotage swapping this realm's two return values is unobservable from
	// here and is recorded as a non-case in the sweep.
	d, c := Totals(owner)
	uassert.Equal(t, d, c, "a balanced book's totals are equal, so the pair is symmetric")
}

// itemRow pulls one item's row out of the register page. The ok column is the
// last cell, so the assertions above test it by suffix rather than by
// splitting — a split would have to agree with the column count and would go
// quietly wrong if a column were added.
func itemRow(t *testing.T, owner address, sku string) string {
	t.Helper()
	for _, line := range strings.Split(Render(owner.String()), "\n") {
		if strings.Contains(line, "["+sku+"](") {
			return line
		}
	}
	t.Fatalf("no row for %s on the register page", sku)
	return ""
}

// ---------------------------------------------------------------------------
// The entry cap. MaxEntriesPerRegister is the one limit a register can reach
// by ordinary use rather than by design — the item and lot caps bound what an
// owner CHOSE to hold, while entries accumulate on every costed Receive and
// Ship forever and are never freed. So the cap is reachable, and what the
// realm does at it is a behaviour rather than a corner.
// ---------------------------------------------------------------------------

// fillBookTo posts cancelling pairs straight onto an owner's book until its
// entry count is exactly `want`. Two things about it are deliberate:
//
//   - It posts on the BOOK, not through Receive. Routing ~8k receipts through
//     the realm costs seconds per suite run, and this suite is run 141 times
//     by tools/test_inventory_sabotage.sh. The subject under test here is the
//     refusal at the cap, not the path that filled it.
//
//   - The pairs CANCEL: (Dr 1300 / Cr 3900) then (Dr 3900 / Cr 1300). Every
//     account's balance is therefore exactly where it started, so the plug
//     identity and Rederive still hold and the register is left SOUND. A fill
//     of one-way postings would reach the cap just as well and would leave
//     the register unsound, which would make every later assertion here
//     ambiguous between "the cap refused" and "the fixture broke the book".
func fillBookTo(t *testing.T, owner address, want int) {
	t.Helper()
	b := mustReg(owner).book
	at := Height()
	for b.EntryCount() < want-1 {
		b.MustPost(at, "fill", []journal.Posting{
			{Account: InventoryCode, Side: journal.Debit, Amount: 1},
			{Account: ContribCode, Side: journal.Credit, Amount: 1},
		})
		b.MustPost(at, "unfill", []journal.Posting{
			{Account: ContribCode, Side: journal.Debit, Amount: 1},
			{Account: InventoryCode, Side: journal.Credit, Amount: 1},
		})
	}
	// The pairs move the count by two, so an odd gap lands one short. Close it
	// with a single balanced entry whose two legs net to zero on their own.
	for b.EntryCount() < want {
		b.MustPost(at, "fill-odd", []journal.Posting{
			{Account: InventoryCode, Side: journal.Debit, Amount: 1},
			{Account: InventoryCode, Side: journal.Credit, Amount: 1},
		})
	}
	uassert.Equal(t, want, b.EntryCount(), "the fixture reached the entry count it meant to")
}

// At the entry cap both write entrypoints refuse, and the refusal posts
// NOTHING: the ledger is exactly where it was before the refused call.
//
// What this test asserts and what it deliberately does not:
//
//   - It asserts the REFUSAL and the UNMOVED LEDGER. Both are true on chain
//     and true in this harness, and the second is what makes the first worth
//     having — a refusal that half-posted would be worse than no refusal.
//
//   - It says nothing about the POOL after the refused Receive. Receive
//     mutates the pool before it posts, and gno test does not roll realm
//     globals back on a caught panic while the chain reverts the whole
//     transaction. So the pool's post-abort state is a HARNESS fact in either
//     direction and asserting it either way would pin the harness rather than
//     the realm. The atomicity this realm relies on is the chain's revert,
//     which is recorded as a declared limit in AUDIT.md and is not something
//     a unit test can either confirm or refute.
//
// The successful receive in the middle is the non-vacuity control: without it
// a book that was simply broken by the fixture would produce the same two
// aborts and the test would pass for the wrong reason.
func TestTheEntryCapRefusesAndPostsNothing(cur realm, t *testing.T) {
	owner := addr("inv-entry-cap")
	const sku = "CAP"
	openAs(cur, owner)
	addFIFOAs(cur, owner, sku, "entry cap item")

	// One costed receipt, so there is quantity on hand for Ship to consume and
	// the book holds exactly one entry.
	receiveAs(cur, owner, sku, qtyA, costA)
	uassert.Equal(t, 1, EntryCount(owner), "the costed receipt made one entry")

	// Fill to one slot short of the cap, and prove the register is still sound
	// after the fixture rather than assuming the cancelling pairs cancelled.
	fillBookTo(t, owner, MaxEntriesPerRegister-1)
	assertSound(t, owner)

	_, entries := Capacity(owner)
	uassert.Equal(t, 1, entries, "one entry slot is left")

	// The control: the last slot is usable, so what follows is the cap
	// refusing and not a broken book.
	receiveAs(cur, owner, sku, qtyB, costB)
	uassert.Equal(t, MaxEntriesPerRegister, EntryCount(owner), "the last slot took the receipt")
	_, entries = Capacity(owner)
	uassert.Equal(t, 0, entries, "and Capacity reports the register full")
	assertSound(t, owner)

	inv, cogs, contrib := InventoryDebit(owner), COGSDebit(owner), ContributedCredit(owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "entry cap reached",
		func() { Receive(cross(cur), sku, qtyA, costA) })

	uassert.Equal(t, MaxEntriesPerRegister, EntryCount(owner), "the refused receipt posted nothing")
	uassert.Equal(t, inv, InventoryDebit(owner), "1300 did not move")
	uassert.Equal(t, contrib, ContributedCredit(owner), "3900 did not move")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "entry cap reached",
		func() { Ship(cross(cur), sku, shipQty) })

	uassert.Equal(t, MaxEntriesPerRegister, EntryCount(owner), "the refused shipment posted nothing")
	uassert.Equal(t, cogs, COGSDebit(owner), "5000 did not move")
	uassert.Equal(t, inv, InventoryDebit(owner), "and 1300 did not move either")

	// NOT assertSound: the two refused calls mutated the pool before they
	// aborted and this harness does not undo that, so the cross-foots are
	// expected to disagree here. See the test's own doc comment.
}

// ---------------------------------------------------------------------------
// Heights. These two are LAST in the file on purpose: SkipHeights is
// process-global and monotone. See the harness note.
// ---------------------------------------------------------------------------

// An item records the height it was added at, which is not the height its
// register was opened at. The sabotage returning the register's openedAt from
// AddedAt was invisible while every item in the suite was added in the same
// block as its register.
func TestAnItemsHeightIsItsOwnNotTheRegisters(cur realm, t *testing.T) {
	owner := addr("inv-item-height")
	openAs(cur, owner)
	opened := OpenedAt(owner)

	// Skip first: SkipHeights replaces the context and drops the staged
	// caller, so addFIFOAs must stage after it.
	testing.SkipHeights(7)
	addFIFOAs(cur, owner, "LATER", "added seven blocks later")

	added := AddedAt(owner, "LATER")
	uassert.Equal(t, opened+7, added, "the item records its own height")
	uassert.NotEqual(t, opened, added, "which is not the register's open height")
	uassert.Equal(t, opened, OpenedAt(owner), "and the register's height did not move")
}

// A posting carries the height it was made at. Both entrypoints are checked
// and the two dates are asserted DIFFERENT, so neither assertion can be
// satisfied by a constant.
func TestAPostingCarriesTheHeightItWasMadeAt(cur realm, t *testing.T) {
	owner := addr("inv-post-height")
	const sku = "ATH"
	openAs(cur, owner)
	addFIFOAs(cur, owner, sku, "height item")

	testing.SkipHeights(13)
	recvHeight := Height()
	uassert.True(t, recvHeight > 0,
		"the fixture height is non-zero, or a posting dated 0 would look right")

	id := receiveAs(cur, owner, sku, qtyA, costA)
	e, ok := mustReg(owner).book.Entry(id)
	uassert.True(t, ok, "the receipt made an entry")
	uassert.Equal(t, recvHeight, e.At, "the receipt is dated at the chain height")

	testing.SkipHeights(2)
	shipHeight := Height()

	// Ship returns the COST, not an id, so the entry is found by the id the
	// book was about to issue.
	shipID := mustReg(owner).book.NextID()
	uassert.Equal(t, fifoCost, shipAs(cur, owner, sku, shipQty))
	se, ok := mustReg(owner).book.Entry(shipID)
	uassert.True(t, ok, "the shipment made an entry")
	uassert.Equal(t, shipHeight, se.At, "the shipment is dated at the chain height")

	uassert.NotEqual(t, e.At, se.At, "the two dates differ, so neither is a constant")
	assertSound(t, owner)
}
