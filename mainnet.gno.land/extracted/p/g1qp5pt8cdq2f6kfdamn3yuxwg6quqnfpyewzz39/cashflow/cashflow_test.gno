package cashflow

import (
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/periods"
)

// Five disciplines run through this file. Each one exists because the obvious
// test of the corresponding claim passes under an implementation that is
// wrong, and in three cases the wrong implementation is the first one anybody
// would write.
//
// First -- and this is the package's central correctness claim -- attribution
// is per ENTRY and the attributed figure comes from the CASH legs alone. A
// test over a fully cash-settled purchase cannot see it: when the whole
// non-cash leg is paid in cash, per-entry and per-leg attribution produce the
// SAME number, so such a test passes under both designs.
// TestPartPaidPurchaseAttributesCashNotAccrual is built so they must disagree:
// an inventory purchase of 100 settled 60 in cash and 40 on account. Per-leg
// reports 100, this package reports 60, and the per-leg statement still adds
// up -- which is precisely why a reconciliation test cannot catch it either.
//
// Second, the determinacy RULE must be distinguished from "take the first
// classifiable leg". Every single-non-cash-leg test passes under both. So the
// rule is asserted in both directions on MULTI-leg entries: two legs agreeing
// must resolve (TestTwoAgreeingLegsResolve), two legs disagreeing must refuse
// with both categories named (TestConflictingLegsAreRefusedNotApportioned),
// and the refusal is asserted to invent NO apportionment -- all three lines
// zero, the whole delta in Unattributed.
//
// Third, the report must stay readable when the split is INCOMPLETE. That is
// the reason NetChange is the book's figure rather than the statement's, and a
// test suite that only ever derives complete reports never exercises it.
// TestIncompleteReportStillReconciles asserts both invariants over a report
// with an unresolved entry in it.
//
// Fourth, the window scoping is documented with two OPPOSITE claims about one
// loop -- the posting content checks are window-scoped, the postings-per-entry
// cap is global -- so each is asserted in its positive form, exactly as
// [p/periods] does: an out-of-window entry carrying an unknown code and a
// malformed posting must NOT error, and an out-of-window entry with 65
// postings MUST. A suite that only feeds in-window garbage cannot tell the two
// apart.
//
// Fifth, the gross/net distinction. Lines carry Inflows and Outflows rather
// than one netted figure, and an assertion on Net() alone passes under a
// netting implementation. TestGrossFlowsAreNotNetted holds a category with
// equal in and out against one with no activity: Net() cannot tell them apart
// and the suite must.

const maxI64 int64 = 9223372036854775807

// minI64 is not -maxI64. It is reachable here through the Outflows column: a
// net of minI64 would need an inflow leg of magnitude 2^63, which no int64
// posting holds, so the accumulator is the door -- two outflow entries of
// maxI64 and 1. checkedAdd refuses the second.
const minI64 int64 = -9223372036854775808

// The chart codes. cash and bank are the declared cash accounts; vault is a
// THIRD asset deliberately left out of Policy.Cash, so "is this code cash?"
// and "is this code an asset?" are different questions in every test below. A
// chart whose only assets are the cash accounts would let isCash pass under an
// implementation that tested the Kind.
const (
	cash      = "1000"
	bank      = "1010"
	vault     = "1020"
	ar        = "1100"
	inventory = "1200"
	equipment = "1500"
	payable   = "2000"
	loan      = "2500"
	capital   = "3000"
	sales     = "4000"
	wages     = "5000"
	unmapped  = "9000"
)

// q1 and q2 tile. Nothing in the package knows what the unit is and these are
// deliberately not timestamps.
var (
	q1    = periods.Window{From: 100, Until: 200}
	q2    = periods.Window{From: 200, Until: 300}
	whole = periods.Window{From: 100, Until: 300}
)

// chart is in the strictly ascending Code order Derive requires. Debits and
// Credits are left zero on purpose: Derive is documented as not reading them,
// and a chart carrying cumulative columns would let a test pass by reading the
// wrong field.
func chart() []journal.Account {
	return []journal.Account{
		{Code: cash, Name: "Cash", Kind: journal.Asset},
		{Code: bank, Name: "Bank", Kind: journal.Asset},
		{Code: vault, Name: "Vault", Kind: journal.Asset},
		{Code: ar, Name: "Receivable", Kind: journal.Asset},
		{Code: inventory, Name: "Inventory", Kind: journal.Asset},
		{Code: equipment, Name: "Equipment", Kind: journal.Asset},
		{Code: payable, Name: "Payable", Kind: journal.Liability},
		{Code: loan, Name: "Loan", Kind: journal.Liability},
		{Code: capital, Name: "Capital", Kind: journal.Equity},
		{Code: sales, Name: "Sales", Kind: journal.Revenue},
		{Code: wages, Name: "Wages", Kind: journal.Expense},
		{Code: unmapped, Name: "Unmapped", Kind: journal.Expense},
	}
}

// policy classifies every chart code except unmapped, which is left
// undeclared on purpose so ReasonUndeclared has a subject in a policy that is
// otherwise complete. Receivables and inventory are OPERATING here, which is
// the case a journal.Kind-based mapping gets wrong -- see the package doc.
func policy() Policy {
	return Policy{
		Cash: []string{cash, bank},
		Rules: []Classification{
			{Code: vault, Category: CategoryInvesting},
			{Code: ar, Category: CategoryOperating},
			{Code: inventory, Category: CategoryOperating},
			{Code: equipment, Category: CategoryInvesting},
			{Code: payable, Category: CategoryOperating},
			{Code: loan, Category: CategoryFinancing},
			{Code: capital, Category: CategoryFinancing},
			{Code: sales, Category: CategoryOperating},
			{Code: wages, Category: CategoryOperating},
		},
	}
}

func dr(code string, amount int64) journal.Posting {
	return journal.Posting{Account: code, Side: journal.Debit, Amount: amount}
}

func cr(code string, amount int64) journal.Posting {
	return journal.Posting{Account: code, Side: journal.Credit, Amount: amount}
}

func entry(id uint64, at int64, ps ...journal.Posting) journal.Entry {
	return journal.Entry{ID: id, At: at, Postings: ps}
}

func mustDerive(t *testing.T, entries []journal.Entry, w periods.Window) Report {
	t.Helper()
	rep, err := Derive(chart(), entries, w, policy(), 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	return rep
}

// assertDeriveErr asserts both halves of the contract: the named error, and
// the zero Report that goes with it. A caller ignoring the error must read
// zeros rather than a half-summed statement, and only the second assertion
// covers that. Borrowed from p/periods, where it is the assertion that caught
// a half-built report being returned beside an error.
func assertDeriveErr(t *testing.T, label string, entries []journal.Entry, w periods.Window, p Policy, opening int64, want error) {
	t.Helper()
	rep, err := Derive(chart(), entries, w, p, opening)
	if err != want {
		t.Fatalf("%s: error = %v, want %v", label, err, want)
	}
	if rep.Entries != 0 || rep.CashEntries != 0 || len(rep.Lines) != 0 ||
		rep.Opening != 0 || rep.NetChange != 0 || rep.Unattributed != 0 ||
		rep.Closing != 0 || len(rep.NetZero) != 0 || len(rep.Unresolved) != 0 ||
		rep.Window != (periods.Window{}) {
		t.Fatalf("%s: want the zero Report on error, got %+v", label, rep)
	}
}

func lineOf(t *testing.T, rep Report, c Category) Line {
	t.Helper()
	l, err := rep.Line(c)
	if err != nil {
		t.Fatalf("Line(%v): %v", c, err)
	}
	return l
}

// assertLine checks a category's gross columns AND its entry count. The count
// is what distinguishes "no activity" from "activity that netted to nothing",
// and an assertion on the columns alone cannot.
func assertLine(t *testing.T, rep Report, c Category, in, out int64, n int) {
	t.Helper()
	l := lineOf(t, rep, c)
	if l.Inflows != in || l.Outflows != out || l.Entries != n {
		t.Fatalf("%v line = {in %d out %d entries %d}, want {in %d out %d entries %d}",
			c, l.Inflows, l.Outflows, l.Entries, in, out, n)
	}
}

// assertInvariants asserts the two documented identities on every successful
// report. It is called from every passing test rather than being its own test,
// because an invariant checked once is an invariant that holds in one case.
func assertInvariants(t *testing.T, rep Report) {
	t.Helper()
	if !rep.Reconciles() {
		t.Fatalf("Reconciles() = false on a Derive report: %+v", rep)
	}
	sum := int64(0)
	for _, l := range rep.Lines {
		sum += l.Net()
	}
	if sum+rep.Unattributed != rep.NetChange {
		t.Fatalf("sum(Net)=%d + Unattributed=%d != NetChange=%d", sum, rep.Unattributed, rep.NetChange)
	}
	if rep.Opening+rep.NetChange != rep.Closing {
		t.Fatalf("Opening=%d + NetChange=%d != Closing=%d", rep.Opening, rep.NetChange, rep.Closing)
	}
	if len(rep.Lines) != NumCategories {
		t.Fatalf("len(Lines) = %d, want %d", len(rep.Lines), NumCategories)
	}
	for i, l := range rep.Lines {
		if l.Category != Category(i+1) {
			t.Fatalf("Lines[%d].Category = %v, want %v", i, l.Category, Category(i+1))
		}
		if l.Inflows < 0 || l.Outflows < 0 {
			t.Fatalf("Lines[%d] has a negative column: %+v", i, l)
		}
	}
	if rep.NetZero == nil || rep.Unresolved == nil || rep.Lines == nil {
		t.Fatalf("a slice is nil on a successful report: %+v", rep)
	}
}

// --- The central claim: per-entry attribution from the cash legs alone -----

// TestPartPaidPurchaseAttributesCashNotAccrual is the test the whole package
// turns on. Per-LEG attribution reports 100 of operating outflow here and
// still reconciles; this package must report 60, which is what left the bank.
func TestPartPaidPurchaseAttributesCashNotAccrual(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(inventory, 100), cr(cash, 60), cr(payable, 40)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	// 60, not 100 (per-leg on inventory) and not 140 (both non-cash legs).
	assertLine(t, rep, CategoryOperating, 0, 60, 1)
	assertLine(t, rep, CategoryInvesting, 0, 0, 0)
	assertLine(t, rep, CategoryFinancing, 0, 0, 0)
	if rep.NetChange != -60 {
		t.Fatalf("NetChange = %d, want -60", rep.NetChange)
	}
	if !rep.Complete() {
		t.Fatalf("want a complete report, unresolved = %+v", rep.Unresolved)
	}
	if rep.Entries != 1 || rep.CashEntries != 1 {
		t.Fatalf("Entries=%d CashEntries=%d, want 1 and 1", rep.Entries, rep.CashEntries)
	}
}

// TestFullySettledPurchaseIsTheVACUOUSCase documents, as a running assertion
// rather than a comment, that the test above is the discriminating one: over a
// fully cash-settled purchase the per-leg and per-entry figures COINCIDE at
// 100, so this test passes under the design the previous one refutes. It is
// kept so that a later reader deleting the part-paid case can see what
// coverage they are removing.
func TestFullySettledPurchaseIsTheVACUOUSCase(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(inventory, 100), cr(cash, 100)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	assertLine(t, rep, CategoryOperating, 0, 100, 1)
}

// TestCashFigureIgnoresNonCashMagnitudes is the same claim in a form where no
// non-cash leg's amount equals the cash movement at all, so an implementation
// reading any single leg's amount reports a number that appears nowhere here.
func TestCashFigureIgnoresNonCashMagnitudes(t *testing.T) {
	// Sell 900 of goods, 250 received now, 650 on account.
	es := []journal.Entry{
		entry(1, 150, dr(cash, 250), dr(ar, 650), cr(sales, 900)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	assertLine(t, rep, CategoryOperating, 250, 0, 1)
	if rep.NetChange != 250 {
		t.Fatalf("NetChange = %d, want 250", rep.NetChange)
	}
}

// TestMultipleCashLegsNetWithinTheEntry covers the cash side of the same loop:
// an entry paying out of two declared cash accounts attributes their NET, and
// an implementation taking the first cash leg reports 40.
func TestMultipleCashLegsNetWithinTheEntry(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(equipment, 100), cr(cash, 40), cr(bank, 60)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	assertLine(t, rep, CategoryInvesting, 0, 100, 1)
}

// TestAccrualOnlyEntryIsSkippedButCounted is the direct method's whole point,
// and it separates Entries from CashEntries. An implementation incrementing
// one counter for both passes every other test in this file.
func TestAccrualOnlyEntryIsSkippedButCounted(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(ar, 500), cr(sales, 500)),      // accrual only
		entry(2, 160, dr(cash, 200), cr(ar, 200)),       // collection
		entry(3, 170, dr(wages, 300), cr(payable, 300)), // accrual only
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	if rep.Entries != 3 {
		t.Fatalf("Entries = %d, want 3", rep.Entries)
	}
	if rep.CashEntries != 1 {
		t.Fatalf("CashEntries = %d, want 1", rep.CashEntries)
	}
	assertLine(t, rep, CategoryOperating, 200, 0, 1)
	if rep.NetChange != 200 {
		t.Fatalf("NetChange = %d, want 200", rep.NetChange)
	}
}

// --- The determinacy rule, asserted in both directions -------------------

// TestTwoAgreeingLegsResolve is the positive half. Two non-cash legs both
// classifying operating must resolve to one line, which fails under an
// implementation refusing anything with more than one non-cash leg.
func TestTwoAgreeingLegsResolve(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(wages, 300), dr(payable, 200), cr(cash, 500)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	assertLine(t, rep, CategoryOperating, 0, 500, 1)
	if !rep.Complete() {
		t.Fatalf("want complete, got %+v", rep.Unresolved)
	}
}

// TestConflictingLegsAreRefusedNotApportioned is the negative half, and the
// assertion that nothing is apportioned is the load-bearing one: a
// proportional split would leave all three identities intact.
func TestConflictingLegsAreRefusedNotApportioned(t *testing.T) {
	// Settle a loan and buy equipment in one payment.
	es := []journal.Entry{
		entry(1, 150, dr(loan, 400), dr(equipment, 600), cr(cash, 1000)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	assertLine(t, rep, CategoryOperating, 0, 0, 0)
	assertLine(t, rep, CategoryInvesting, 0, 0, 0)
	assertLine(t, rep, CategoryFinancing, 0, 0, 0)

	if rep.NetChange != -1000 {
		t.Fatalf("NetChange = %d, want -1000", rep.NetChange)
	}
	if rep.Unattributed != -1000 {
		t.Fatalf("Unattributed = %d, want -1000", rep.Unattributed)
	}
	if rep.Complete() {
		t.Fatalf("want an incomplete report")
	}
	if len(rep.Unresolved) != 1 {
		t.Fatalf("len(Unresolved) = %d, want 1", len(rep.Unresolved))
	}
	u := rep.Unresolved[0]
	if u.EntryID != 1 || u.Reason != ReasonConflict || u.Net != -1000 {
		t.Fatalf("Unresolved[0] = %+v, want {1 conflict -1000}", u)
	}
	if len(u.Categories) != 2 ||
		u.Categories[0] != CategoryInvesting || u.Categories[1] != CategoryFinancing {
		t.Fatalf("Categories = %v, want [investing financing]", u.Categories)
	}
	if len(u.Codes) != 0 {
		t.Fatalf("Codes = %v, want empty on a conflict", u.Codes)
	}
}

// TestConflictCategoriesAreOrderIndependent asserts the documented reason the
// set is sorted: the same conflict posted in the other order must produce an
// identical record. Under posting-order reporting these two disagree.
func TestConflictCategoriesAreOrderIndependent(t *testing.T) {
	a := mustDerive(t, []journal.Entry{
		entry(1, 150, dr(loan, 400), dr(equipment, 600), cr(cash, 1000)),
	}, q1)
	b := mustDerive(t, []journal.Entry{
		entry(1, 150, dr(equipment, 600), dr(loan, 400), cr(cash, 1000)),
	}, q1)
	ca, cb := a.Unresolved[0].Categories, b.Unresolved[0].Categories
	if len(ca) != len(cb) {
		t.Fatalf("lengths differ: %v vs %v", ca, cb)
	}
	for i := range ca {
		if ca[i] != cb[i] {
			t.Fatalf("Categories differ by posting order: %v vs %v", ca, cb)
		}
	}
}

// TestAllThreeCategoriesConflict covers the full set, which is where a
// two-element conflict representation would break.
func TestAllThreeCategoriesConflict(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(loan, 100), dr(equipment, 100), dr(wages, 100), cr(cash, 300)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	u := rep.Unresolved[0]
	if len(u.Categories) != 3 {
		t.Fatalf("Categories = %v, want all three", u.Categories)
	}
	for i, want := range []Category{CategoryOperating, CategoryInvesting, CategoryFinancing} {
		if u.Categories[i] != want {
			t.Fatalf("Categories[%d] = %v, want %v", i, u.Categories[i], want)
		}
	}
}

// TestUndeclaredCodeIsNamedNotDefaulted asserts the no-default-bucket rule.
// The failure it guards against -- silently filing an undeclared account as
// operating -- produces a complete report that reconciles.
func TestUndeclaredCodeIsNamedNotDefaulted(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(unmapped, 700), cr(cash, 700)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	assertLine(t, rep, CategoryOperating, 0, 0, 0)
	if rep.Unattributed != -700 {
		t.Fatalf("Unattributed = %d, want -700", rep.Unattributed)
	}
	u := rep.Unresolved[0]
	if u.Reason != ReasonUndeclared {
		t.Fatalf("Reason = %v, want undeclared", u.Reason)
	}
	if len(u.Codes) != 1 || u.Codes[0] != unmapped {
		t.Fatalf("Codes = %v, want [%s]", u.Codes, unmapped)
	}
	if len(u.Categories) != 0 {
		t.Fatalf("Categories = %v, want empty on undeclared", u.Categories)
	}
}

// TestUndeclaredCodeIsNamedEvenWhenOneOtherLegClassifies is the case between
// the two tests either side of it, and the gap it fills was measured rather
// than reasoned: deleting the `len(codes) > 0` term from the determinacy
// condition -- leaving `if len(cats) != 1` -- left the whole suite green.
//
// Neither neighbour can see it. The entry above has an undeclared leg and NO
// classifiable one, so cats is empty and `len(cats) != 1` refuses it anyway.
// The entry below has TWO classifiable legs, so `len(cats) != 1` refuses it
// too. The mutation is observable only on an entry with an undeclared leg and
// EXACTLY ONE declared category: that is where "refuse, and name the code"
// and "default to the one category that did classify" part company, and
// defaulting is the more attractive of the two to write.
//
// The report must not be rescued by the leg that happened to classify: 100 of
// cash moved, 60 of it explained, and attributing the whole 100 to operating
// publishes a complete statement whose operating line is 40 too large.
func TestUndeclaredCodeIsNamedEvenWhenOneOtherLegClassifies(t *testing.T) {
	es := []journal.Entry{
		// inventory is OPERATING in policy(); unmapped is declared nowhere.
		entry(1, 150, dr(inventory, 60), dr(unmapped, 40), cr(cash, 100)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	if len(rep.Unresolved) != 1 {
		t.Fatalf("Unresolved = %+v, want exactly one record", rep.Unresolved)
	}
	u := rep.Unresolved[0]
	if u.Reason != ReasonUndeclared {
		t.Fatalf("Reason = %v, want undeclared despite one leg classifying", u.Reason)
	}
	if len(u.Codes) != 1 || u.Codes[0] != unmapped {
		t.Fatalf("Codes = %v, want [%s]", u.Codes, unmapped)
	}
	if u.Net != -100 {
		t.Fatalf("Unresolved.Net = %d, want -100", u.Net)
	}
	// The assertion that fails under the mutation: the operating line stays
	// empty and the whole movement is residual.
	assertLine(t, rep, CategoryOperating, 0, 0, 0)
	if rep.Unattributed != -100 {
		t.Fatalf("Unattributed = %d, want -100 (nothing may be attributed)", rep.Unattributed)
	}
	if rep.Complete() {
		t.Fatalf("a report with an undeclared code must not be Complete")
	}
}

// TestUndeclaredTakesPrecedenceOverConflict asserts the documented precedence
// on an entry that is BOTH. An implementation checking conflict first reports
// a conflict and conceals the one actionable fact.
func TestUndeclaredTakesPrecedenceOverConflict(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(loan, 100), dr(equipment, 100), dr(unmapped, 100), cr(cash, 300)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	u := rep.Unresolved[0]
	if u.Reason != ReasonUndeclared {
		t.Fatalf("Reason = %v, want undeclared to win over conflict", u.Reason)
	}
	if len(u.Codes) != 1 || u.Codes[0] != unmapped {
		t.Fatalf("Codes = %v, want [%s]", u.Codes, unmapped)
	}
	if len(u.Categories) != 0 {
		t.Fatalf("Categories = %v, want empty when undeclared wins", u.Categories)
	}
}

// TestUndeclaredCodesAreDeduplicatedInPostingOrder covers both halves of that
// field's contract at once.
func TestUndeclaredCodesAreDeduplicatedInPostingOrder(t *testing.T) {
	// vault is classified; unmapped is not. Post unmapped twice, and a second
	// undeclared code is impossible with this chart, so the ordering half is
	// asserted by a second policy that drops two rules.
	es := []journal.Entry{
		entry(1, 150, dr(unmapped, 100), dr(unmapped, 200), cr(cash, 300)),
	}
	rep := mustDerive(t, es, q1)
	if got := rep.Unresolved[0].Codes; len(got) != 1 || got[0] != unmapped {
		t.Fatalf("Codes = %v, want the code once", got)
	}

	// Posting order, not ascending: wages (5000) posted before ar (1100).
	p := policy()
	kept := make([]Classification, 0, len(p.Rules))
	for _, r := range p.Rules {
		if r.Code != ar && r.Code != wages {
			kept = append(kept, r)
		}
	}
	p.Rules = kept
	rep2, err := Derive(chart(), []journal.Entry{
		entry(1, 150, dr(wages, 100), dr(ar, 200), cr(cash, 300)),
	}, q1, p, 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	got := rep2.Unresolved[0].Codes
	if len(got) != 2 || got[0] != wages || got[1] != ar {
		t.Fatalf("Codes = %v, want [%s %s] in posting order", got, wages, ar)
	}
}

// --- NetZero: cash moved, but not on net ---------------------------------

// TestCashToCashTransferIsNetZeroNotUnresolved is an ordering test on the
// inner loop. A transfer between two declared cash accounts has NO non-cash
// legs, so an implementation demanding exactly one category BEFORE testing the
// net reports it unresolved -- which manufactures a census item out of a
// non-event, and inflates Unattributed by zero so no identity catches it.
func TestCashToCashTransferIsNetZeroNotUnresolved(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(bank, 500), cr(cash, 500)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	if len(rep.NetZero) != 1 || rep.NetZero[0] != 1 {
		t.Fatalf("NetZero = %v, want [1]", rep.NetZero)
	}
	if len(rep.Unresolved) != 0 {
		t.Fatalf("Unresolved = %+v, want none", rep.Unresolved)
	}
	if !rep.Complete() {
		t.Fatalf("a net-zero transfer must not make the report incomplete")
	}
	if rep.CashEntries != 1 {
		t.Fatalf("CashEntries = %d, want 1", rep.CashEntries)
	}
	if rep.NetChange != 0 {
		t.Fatalf("NetChange = %d, want 0", rep.NetChange)
	}
	assertLine(t, rep, CategoryOperating, 0, 0, 0)
}

// TestNetZeroWithConflictingNonCashLegsIsStillNetZero is the sharper form: the
// entry WOULD be a conflict if it were classified, and must not be, because
// there is nothing to attribute. This is the case that fixes the order of the
// two checks rather than leaving it to chance.
func TestNetZeroWithConflictingNonCashLegsIsStillNetZero(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 300), dr(loan, 100), dr(equipment, 100),
			cr(bank, 300), cr(capital, 200)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	if len(rep.NetZero) != 1 || len(rep.Unresolved) != 0 {
		t.Fatalf("NetZero=%v Unresolved=%+v, want the entry in NetZero only",
			rep.NetZero, rep.Unresolved)
	}
}

// TestUnbalancedCashOnlyEntryHasItsOwnReason covers ReasonUnbalanced. It is
// reachable only from a hand-built slice -- journal cannot emit it -- and it
// exists so that a conflict record always carries at least two categories,
// which the conflict tests above assert.
func TestUnbalancedCashOnlyEntryHasItsOwnReason(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 100), cr(bank, 40)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	if len(rep.Unresolved) != 1 {
		t.Fatalf("len(Unresolved) = %d, want 1", len(rep.Unresolved))
	}
	u := rep.Unresolved[0]
	if u.Reason != ReasonUnbalanced {
		t.Fatalf("Reason = %v, want unbalanced (NOT conflict with an empty set)", u.Reason)
	}
	if len(u.Categories) != 0 || len(u.Codes) != 0 {
		t.Fatalf("want both sets empty, got %+v", u)
	}
	if u.Net != 60 || rep.Unattributed != 60 {
		t.Fatalf("Net=%d Unattributed=%d, want 60 and 60", u.Net, rep.Unattributed)
	}
}

// --- The report stays readable when the split is incomplete --------------

// TestIncompleteReportStillReconciles is the reason NetChange is the book's
// figure. One resolved entry, one conflicted, one undeclared: both identities
// must still hold, and Closing must still be the true closing position.
func TestIncompleteReportStillReconciles(t *testing.T) {
	es := []journal.Entry{
		entry(1, 110, dr(cash, 1000), cr(capital, 1000)),                 // financing in
		entry(2, 120, dr(loan, 400), dr(equipment, 600), cr(cash, 1000)), // conflict
		entry(3, 130, dr(unmapped, 250), cr(bank, 250)),                  // undeclared
		entry(4, 140, dr(wages, 300), cr(cash, 300)),                     // operating out
	}
	rep, err := Derive(chart(), es, q1, policy(), 5000)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	assertInvariants(t, rep)

	assertLine(t, rep, CategoryOperating, 0, 300, 1)
	assertLine(t, rep, CategoryInvesting, 0, 0, 0)
	assertLine(t, rep, CategoryFinancing, 1000, 0, 1)

	if rep.NetChange != -550 { // +1000 -1000 -250 -300
		t.Fatalf("NetChange = %d, want -550", rep.NetChange)
	}
	if rep.Unattributed != -1250 { // -1000 conflict, -250 undeclared
		t.Fatalf("Unattributed = %d, want -1250", rep.Unattributed)
	}
	if rep.Closing != 4450 {
		t.Fatalf("Closing = %d, want 4450", rep.Closing)
	}
	if rep.Complete() {
		t.Fatalf("want incomplete")
	}
	if len(rep.Unresolved) != 2 {
		t.Fatalf("len(Unresolved) = %d, want 2", len(rep.Unresolved))
	}
	if rep.Unresolved[0].EntryID != 2 || rep.Unresolved[1].EntryID != 3 {
		t.Fatalf("Unresolved IDs = %d,%d, want 2,3 in entry order",
			rep.Unresolved[0].EntryID, rep.Unresolved[1].EntryID)
	}
}

// TestCompleteIsNotCorrect is the documented limitation as a running
// assertion: a policy that files everything in the wrong category produces a
// COMPLETE report that reconciles. If this test ever fails, something started
// validating a policy it cannot validate.
func TestCompleteIsNotCorrect(t *testing.T) {
	p := policy()
	// Reclassify the whole working-capital cycle as investing -- the exact
	// error a journal.Kind-based mapping makes.
	for i := range p.Rules {
		if p.Rules[i].Code == ar || p.Rules[i].Code == inventory {
			p.Rules[i].Category = CategoryInvesting
		}
	}
	rep, err := Derive(chart(), []journal.Entry{
		entry(1, 150, dr(cash, 400), cr(ar, 400)),
	}, q1, p, 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if !rep.Complete() || !rep.Reconciles() {
		t.Fatalf("a wrong-but-total policy must still read complete: %+v", rep)
	}
	assertLine(t, rep, CategoryInvesting, 400, 0, 1)
	assertLine(t, rep, CategoryOperating, 0, 0, 0)
}

// --- Gross, not net ------------------------------------------------------

// TestGrossFlowsAreNotNetted holds a busy category against an idle one. Net()
// reports 0 for both; the columns and the entry count are what distinguish
// them, and a netting implementation passes any Net()-only assertion.
func TestGrossFlowsAreNotNetted(t *testing.T) {
	es := []journal.Entry{
		entry(1, 110, dr(cash, 1000), cr(ar, 1000)),
		entry(2, 120, dr(wages, 1000), cr(cash, 1000)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)

	op := lineOf(t, rep, CategoryOperating)
	idle := lineOf(t, rep, CategoryFinancing)
	if op.Net() != 0 || idle.Net() != 0 {
		t.Fatalf("both nets should be 0: op=%d idle=%d", op.Net(), idle.Net())
	}
	if op.Inflows != 1000 || op.Outflows != 1000 || op.Entries != 2 {
		t.Fatalf("operating = %+v, want 1000/1000/2", op)
	}
	if idle.Inflows != 0 || idle.Outflows != 0 || idle.Entries != 0 {
		t.Fatalf("financing = %+v, want all zero", idle)
	}
}

// TestSignConventionDebitInflowCreditOutflow asserts the convention directly,
// on both sides, because an inverted implementation reconciles perfectly.
func TestSignConventionDebitInflowCreditOutflow(t *testing.T) {
	in := mustDerive(t, []journal.Entry{
		entry(1, 150, dr(cash, 700), cr(capital, 700)),
	}, q1)
	assertLine(t, in, CategoryFinancing, 700, 0, 1)
	if in.NetChange != 700 {
		t.Fatalf("a debit to cash must be an INFLOW: NetChange = %d", in.NetChange)
	}

	out := mustDerive(t, []journal.Entry{
		entry(1, 150, dr(loan, 700), cr(cash, 700)),
	}, q1)
	assertLine(t, out, CategoryFinancing, 0, 700, 1)
	if out.NetChange != -700 {
		t.Fatalf("a credit to cash must be an OUTFLOW: NetChange = %d", out.NetChange)
	}
}

// --- Window scoping, both opposite claims in their positive form ---------

func TestWindowBoundariesOnBothSides(t *testing.T) {
	es := []journal.Entry{
		entry(1, 100, dr(cash, 10), cr(capital, 10)), // exactly From: IN
		entry(2, 199, dr(cash, 20), cr(capital, 20)), // last in window: IN
		entry(3, 200, dr(cash, 40), cr(capital, 40)), // exactly Until: OUT
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	if rep.Entries != 2 || rep.NetChange != 30 {
		t.Fatalf("Entries=%d NetChange=%d, want 2 and 30 (half-open [From,Until))",
			rep.Entries, rep.NetChange)
	}
	if !q1.Contains(100) || q1.Contains(200) {
		t.Fatalf("Window.Contains disagrees with the half-open convention")
	}
}

func TestTilingWindowsRecoverTheWhole(t *testing.T) {
	es := []journal.Entry{
		entry(1, 110, dr(cash, 100), cr(capital, 100)),
		entry(2, 190, dr(wages, 30), cr(cash, 30)),
		entry(3, 200, dr(cash, 500), cr(loan, 500)),
		entry(4, 290, dr(equipment, 70), cr(bank, 70)),
	}
	a := mustDerive(t, es, q1)
	b := mustDerive(t, es, q2)
	w := mustDerive(t, es, whole)
	if !q1.Tiles(q2) {
		t.Fatalf("q1 must tile q2")
	}
	if a.NetChange+b.NetChange != w.NetChange {
		t.Fatalf("tiling windows do not sum: %d + %d != %d",
			a.NetChange, b.NetChange, w.NetChange)
	}
	if a.Entries+b.Entries != w.Entries {
		t.Fatalf("entry counts do not sum: %d + %d != %d", a.Entries, b.Entries, w.Entries)
	}
	for _, c := range []Category{CategoryOperating, CategoryInvesting, CategoryFinancing} {
		la, lb, lw := lineOf(t, a, c), lineOf(t, b, c), lineOf(t, w, c)
		if la.Inflows+lb.Inflows != lw.Inflows || la.Outflows+lb.Outflows != lw.Outflows {
			t.Fatalf("%v columns do not sum across the tiling: %+v %+v %+v", c, la, lb, lw)
		}
	}
}

// TestOutOfWindowPostingsAreNotContentChecked is the positive form of the
// WINDOW-SCOPED claim. An out-of-window entry carrying an unknown code, a
// zero amount and an invalid side must NOT error.
func TestOutOfWindowPostingsAreNotContentChecked(t *testing.T) {
	es := []journal.Entry{
		{ID: 1, At: 50, Postings: []journal.Posting{
			{Account: "no-such-code", Side: journal.Side(9), Amount: 0},
			{Account: "also-absent", Side: journal.Debit, Amount: -5},
		}},
		entry(2, 150, dr(cash, 10), cr(capital, 10)),
	}
	rep := mustDerive(t, es, q1)
	assertInvariants(t, rep)
	if rep.Entries != 1 || rep.NetChange != 10 {
		t.Fatalf("Entries=%d NetChange=%d, want 1 and 10", rep.Entries, rep.NetChange)
	}
}

// TestPostingsCapIsGlobalNotWindowScoped is the positive form of the opposite
// claim, and the two tests together are what make the documented asymmetry
// checkable rather than asserted.
func TestPostingsCapIsGlobalNotWindowScoped(t *testing.T) {
	ps := make([]journal.Posting, 0, journal.MaxPostingsPerEntry+1)
	for i := 0; i <= journal.MaxPostingsPerEntry; i++ {
		ps = append(ps, dr(cash, 1))
	}
	assertDeriveErr(t, "65 postings OUT of window",
		[]journal.Entry{{ID: 1, At: 50, Postings: ps}},
		q1, policy(), 0, ErrTooManyPostings)

	// And at exactly the cap, out of window, it must be accepted.
	rep, err := Derive(chart(), []journal.Entry{
		{ID: 1, At: 50, Postings: ps[:journal.MaxPostingsPerEntry]},
		entry(2, 150, dr(cash, 10), cr(capital, 10)),
	}, q1, policy(), 0)
	if err != nil {
		t.Fatalf("exactly MaxPostingsPerEntry must be accepted: %v", err)
	}
	if rep.NetChange != 10 {
		t.Fatalf("NetChange = %d, want 10", rep.NetChange)
	}
}

func TestInWindowPostingsAreContentChecked(t *testing.T) {
	assertDeriveErr(t, "unknown code in window",
		[]journal.Entry{entry(1, 150, dr("no-such-code", 10), cr(capital, 10))},
		q1, policy(), 0, ErrUnknownAccount)
	assertDeriveErr(t, "invalid side in window",
		[]journal.Entry{{ID: 1, At: 150, Postings: []journal.Posting{
			{Account: cash, Side: journal.Side(9), Amount: 10},
		}}},
		q1, policy(), 0, ErrInvalidPosting)
	assertDeriveErr(t, "zero amount in window",
		[]journal.Entry{entry(1, 150, dr(cash, 0))},
		q1, policy(), 0, ErrInvalidPosting)
	assertDeriveErr(t, "negative amount in window",
		[]journal.Entry{entry(1, 150, dr(cash, -10))},
		q1, policy(), 0, ErrInvalidPosting)
}

// --- Preconditions -------------------------------------------------------

func TestInvalidWindowIsRefused(t *testing.T) {
	for _, w := range []periods.Window{
		{From: 0, Until: 0},
		{From: 200, Until: 100},
		{From: -1, Until: 100},
		{},
	} {
		assertDeriveErr(t, "invalid window", nil, w, policy(), 0, ErrInvalidWindow)
	}
}

func TestChartPreconditions(t *testing.T) {
	bad := []journal.Account{
		{Code: bank, Kind: journal.Asset}, // 1010 before 1000: descending
		{Code: cash, Kind: journal.Asset},
	}
	if _, err := Derive(bad, nil, q1, policy(), 0); err != ErrChartNotSorted {
		t.Fatalf("descending chart: err = %v, want ErrChartNotSorted", err)
	}
	dup := []journal.Account{
		{Code: cash, Kind: journal.Asset},
		{Code: cash, Kind: journal.Asset},
	}
	if _, err := Derive(dup, nil, q1, policy(), 0); err != ErrChartNotSorted {
		t.Fatalf("duplicate code: err = %v, want ErrChartNotSorted (STRICTLY ascending)", err)
	}
	kind := []journal.Account{
		{Code: cash, Kind: journal.Asset},
		{Code: bank, Kind: journal.Kind(9)},
	}
	if _, err := Derive(kind, nil, q1, policy(), 0); err != ErrInvalidKind {
		t.Fatalf("invalid kind: err = %v, want ErrInvalidKind", err)
	}
}

func TestEntryPreconditions(t *testing.T) {
	assertDeriveErr(t, "descending IDs", []journal.Entry{
		entry(2, 150, dr(cash, 10), cr(capital, 10)),
		entry(1, 160, dr(cash, 10), cr(capital, 10)),
	}, q1, policy(), 0, ErrEntriesNotSorted)
	assertDeriveErr(t, "duplicate IDs", []journal.Entry{
		entry(1, 150, dr(cash, 10), cr(capital, 10)),
		entry(1, 160, dr(cash, 10), cr(capital, 10)),
	}, q1, policy(), 0, ErrEntriesNotSorted)
}

// Sized from periods.MaxAccounts and periods.MaxEntries, never from this
// package's own MaxAccounts / MaxEntries. The local constants are declared
// `= periods.MaxAccounts` and `= periods.MaxEntries`, so a fixture sized from
// the LOCAL copy agrees with every value that copy could be restated as --
// including a restatement that has since gone stale -- and asserts internal
// consistency rather than the coupling. The coupling itself is asserted
// directly by TestBoundsAgreeWithTheUpstreamPackages; this is about the
// fixture not silently agreeing with a wrong bound.
func TestBoundsAreRefusedAtTheEdge(t *testing.T) {
	// periods.MaxAccounts + 1 chart rows. Codes must stay strictly ascending,
	// and the length check is documented as running BEFORE the ordering walk,
	// so this asserts the bound and not the sort.
	over := make([]journal.Account, 0, periods.MaxAccounts+1)
	for i := 0; i <= periods.MaxAccounts; i++ {
		over = append(over, journal.Account{Code: padCode(i), Kind: journal.Asset})
	}
	if _, err := Derive(over, nil, q1, policy(), 0); err != ErrTooManyAccounts {
		t.Fatalf("MaxAccounts+1: err = %v, want ErrTooManyAccounts", err)
	}

	many := make([]journal.Entry, 0, periods.MaxEntries+1)
	for i := 0; i <= periods.MaxEntries; i++ {
		many = append(many, entry(uint64(i+1), 50, dr(cash, 1), cr(capital, 1)))
	}
	assertDeriveErr(t, "MaxEntries+1", many, q1, policy(), 0, ErrTooManyEntries)
}

// TestPolicyCashCapIsEnforced covers the POLICY caps, which are a different
// comparison from the chart cap above and were covered by nothing: the chart
// fixture exercises `len(chart) > MaxAccounts` in Derive's preamble, while
// this one exercises `len(p.Cash) > MaxAccounts` inside validatePolicy. The
// off-by-one sabotage on the policy line was UNCAUGHT with the chart edge
// test already green.
func TestPolicyCashCapIsEnforced(t *testing.T) {
	over := make([]string, 0, periods.MaxAccounts+1)
	for i := 0; i <= periods.MaxAccounts; i++ {
		over = append(over, padCode(i))
	}
	assertDeriveErr(t, "Policy.Cash at MaxAccounts+1", nil, q1,
		Policy{Cash: over}, 0, ErrTooManyAccounts)

	// And at the bound: refused for the right reason. validatePolicy checks
	// the length BEFORE walking the cash codes, so one code short of the cap
	// must get as far as the chart lookup.
	exact := make([]string, 0, periods.MaxAccounts)
	for i := 0; i < periods.MaxAccounts; i++ {
		exact = append(exact, padCode(i))
	}
	assertDeriveErr(t, "Policy.Cash at MaxAccounts", nil, q1,
		Policy{Cash: exact}, 0, ErrUnknownCashAccount)
}

// TestPolicyRuleCapIsEnforced is the Rules half of the same `||`. Either side
// of a two-term condition can be deleted without the other noticing.
func TestPolicyRuleCapIsEnforced(t *testing.T) {
	over := make([]Classification, 0, periods.MaxAccounts+1)
	for i := 0; i <= periods.MaxAccounts; i++ {
		over = append(over, Classification{Code: padCode(i), Category: CategoryOperating})
	}
	assertDeriveErr(t, "Policy.Rules at MaxAccounts+1", nil, q1,
		Policy{Cash: []string{cash, bank}, Rules: over}, 0, ErrTooManyAccounts)
}

// padCode produces strictly ascending fixed-width codes, so sorting them as
// strings agrees with sorting them as numbers. A plain itoa gives "10" < "9"
// and the chart would be rejected for the wrong reason.
func padCode(i int) string {
	const digits = "0123456789"
	b := []byte("00000000")
	for p := 7; p >= 0 && i > 0; p-- {
		b[p] = digits[i%10]
		i /= 10
	}
	return string(b)
}

// --- The policy is the trust boundary, and it IS validated against the chart

func TestPolicyPreconditions(t *testing.T) {
	type tc struct {
		label string
		mut   func(p *Policy)
		want  error
	}
	cases := []tc{
		{"no cash accounts", func(p *Policy) { p.Cash = nil }, ErrNoCashAccounts},
		{"empty cash slice", func(p *Policy) { p.Cash = []string{} }, ErrNoCashAccounts},
		{"cash descending", func(p *Policy) { p.Cash = []string{bank, cash} }, ErrCashNotSorted},
		{"cash duplicated", func(p *Policy) { p.Cash = []string{cash, cash} }, ErrCashNotSorted},
		{"cash absent from chart", func(p *Policy) {
			p.Cash = []string{cash, "no-such-code"}
		}, ErrUnknownCashAccount},
		{"rules descending", func(p *Policy) {
			p.Rules = []Classification{
				{Code: loan, Category: CategoryFinancing},
				{Code: ar, Category: CategoryOperating},
			}
		}, ErrRulesNotSorted},
		{"rules duplicated", func(p *Policy) {
			p.Rules = []Classification{
				{Code: ar, Category: CategoryOperating},
				{Code: ar, Category: CategoryOperating},
			}
		}, ErrRulesNotSorted},
		{"rule category zero value", func(p *Policy) {
			p.Rules = []Classification{{Code: ar}}
		}, ErrInvalidCategory},
		{"rule category out of range", func(p *Policy) {
			p.Rules = []Classification{{Code: ar, Category: Category(9)}}
		}, ErrInvalidCategory},
		{"rule names an absent code", func(p *Policy) {
			p.Rules = []Classification{{Code: "no-such-code", Category: CategoryOperating}}
		}, ErrUnknownRuleAccount},
		{"a cash code is also classified", func(p *Policy) {
			p.Rules = []Classification{{Code: cash, Category: CategoryOperating}}
		}, ErrCashAccountClassified},
	}
	for _, c := range cases {
		p := policy()
		c.mut(&p)
		assertDeriveErr(t, c.label, nil, q1, p, 0, c.want)
	}
}

// TestCashMustBeAnAsset is the sign convention's guard, and the test states
// the cost the package doc admits to: an overdraft carried as a liability
// CANNOT be declared as cash. Both halves are asserted, because the refusal is
// only defensible if the accepted case is genuinely an asset.
func TestCashMustBeAnAsset(t *testing.T) {
	for _, code := range []string{payable, capital, sales, wages} {
		p := policy()
		p.Cash = append([]string{}, p.Cash...)
		// Keep ascending: every one of these codes sorts after bank.
		p.Cash = append(p.Cash, code)
		p.Rules = dropRule(p.Rules, code)
		assertDeriveErr(t, "non-asset declared as cash: "+code, nil, q1, p, 0,
			ErrCashAccountNotAsset)
	}
	// vault is an asset that is NOT currently cash, so promoting it must be
	// accepted -- which is what proves the check tests the Kind and not
	// membership of some hard-coded set.
	p := policy()
	p.Cash = []string{cash, bank, vault}
	p.Rules = dropRule(p.Rules, vault)
	if _, err := Derive(chart(), nil, q1, p, 0); err != nil {
		t.Fatalf("promoting an asset to cash must be accepted: %v", err)
	}
}

func dropRule(rules []Classification, code string) []Classification {
	out := make([]Classification, 0, len(rules))
	for _, r := range rules {
		if r.Code != code {
			out = append(out, r)
		}
	}
	return out
}

// TestDeclaringAReceivableAsCashProducesAPlausibleWrongReport is the trust
// boundary as a running assertion. If this ever starts erroring, something
// began validating a declaration this package has no way to validate -- and
// the package doc's limitation would then be the stale claim.
func TestDeclaringAReceivableAsCashProducesAPlausibleWrongReport(t *testing.T) {
	p := policy()
	p.Cash = []string{cash, ar} // ar is an Asset, so the Kind check passes
	p.Rules = dropRule(p.Rules, ar)
	rep, err := Derive(chart(), []journal.Entry{
		entry(1, 150, dr(ar, 400), cr(sales, 400)), // a CREDIT sale: no cash moved
	}, q1, p, 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if !rep.Reconciles() || !rep.Complete() {
		t.Fatalf("the wrong report must still look sound: %+v", rep)
	}
	if rep.NetChange != 400 {
		t.Fatalf("NetChange = %d, want the WRONG 400 this declaration produces", rep.NetChange)
	}
}

// --- Opening, closing, and the inherited limitation ----------------------

func TestOpeningIsEchoedAndClosingDerived(t *testing.T) {
	for _, opening := range []int64{0, 1, 9999, -500} {
		rep, err := Derive(chart(), []journal.Entry{
			entry(1, 150, dr(cash, 250), cr(sales, 250)),
		}, q1, policy(), opening)
		if err != nil {
			t.Fatalf("Derive(opening=%d): %v", opening, err)
		}
		if rep.Opening != opening {
			t.Fatalf("Opening = %d, want %d echoed back unchanged", rep.Opening, opening)
		}
		if rep.Closing != opening+250 {
			t.Fatalf("Closing = %d, want %d", rep.Closing, opening+250)
		}
		assertInvariants(t, rep)
	}
}

func TestEmptyWindowIsAQuietPeriodNotAnError(t *testing.T) {
	rep, err := Derive(chart(), []journal.Entry{
		entry(1, 50, dr(cash, 10), cr(capital, 10)),
	}, q1, policy(), 777)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	assertInvariants(t, rep)
	if rep.Entries != 0 || rep.CashEntries != 0 || rep.NetChange != 0 {
		t.Fatalf("want a zeroed quiet period, got %+v", rep)
	}
	if rep.Closing != 777 {
		t.Fatalf("Closing = %d, want the opening 777", rep.Closing)
	}
	if rep.Window != q1 {
		t.Fatalf("Window = %+v, want it echoed back", rep.Window)
	}
	if len(rep.Lines) != NumCategories {
		t.Fatalf("a quiet period must still have all %d lines", NumCategories)
	}
}

func TestNilEntriesAndNilChartAreAcceptedWithANonEmptyPolicyChart(t *testing.T) {
	// A nil chart cannot satisfy the policy, so the empty case is the policy's
	// refusal rather than the chart's -- asserted so the two are not confused.
	if _, err := Derive(nil, nil, q1, policy(), 0); err != ErrUnknownCashAccount {
		t.Fatalf("nil chart: err = %v, want ErrUnknownCashAccount", err)
	}
}

// --- Overflow, at every accumulation site --------------------------------

func TestOverflowAtEachAccumulator(t *testing.T) {
	// 1. the entry-level cash total, across two cash legs.
	assertDeriveErr(t, "entry-level cash total", []journal.Entry{
		entry(1, 150, dr(cash, maxI64), dr(bank, 1), cr(sales, maxI64)),
	}, q1, policy(), 0, ErrOverflow)

	// 2. NetChange, across two entries.
	assertDeriveErr(t, "NetChange", []journal.Entry{
		entry(1, 150, dr(cash, maxI64), cr(sales, maxI64)),
		entry(2, 160, dr(cash, 1), cr(sales, 1)),
	}, q1, policy(), 0, ErrOverflow)

	// 3. the Outflows column, via the negative accumulator. Reached here
	//    rather than needing an offset because Outflows is the MAGNITUDE
	//    column: at -maxI64 of NetChange the column already holds maxI64, so
	//    one more unit refuses in the column while NetChange would still have
	//    minI64 to spare.
	assertDeriveErr(t, "Outflows column", []journal.Entry{
		entry(1, 150, dr(wages, maxI64), cr(cash, maxI64)),
		entry(2, 160, dr(wages, 1), cr(cash, 1)),
	}, q1, policy(), 0, ErrOverflow)

	// 4. Closing, from the opening balance.
	assertDeriveErr(t, "Closing", []journal.Entry{
		entry(1, 150, dr(cash, maxI64), cr(sales, maxI64)),
	}, q1, policy(), 1, ErrOverflow)

	// The Inflows column and the Unattributed accumulator are NOT in this
	// table, and the reason is a finding rather than a convenience: each one
	// moves in lockstep with NetChange under same-signed input, so NetChange
	// refuses at the same moment or sooner and the guard under test never
	// runs. Both need an OFFSETTING entry to hold NetChange in range, and each
	// gets its own test below. A table that "covered" them by stacking
	// same-signed entries would have been asserting NetChange's guard twice
	// under two other names -- which is what the first version of this test
	// did, and the Unattributed row failed rather than passing vacuously only
	// because minI64 is representable and the two-entry sum landed exactly on
	// it.
}

// TestInflowsColumnOverflowsIndependentlyOfNetChange reaches the Inflows
// accumulator, which the table above cannot: NetChange and a single category's
// Inflows move together under same-signed entries, so the column is only
// reachable when an offsetting OUTFLOW keeps NetChange in range.
func TestInflowsColumnOverflowsIndependentlyOfNetChange(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, maxI64), cr(sales, maxI64)),     // operating in: maxI64
		entry(2, 160, dr(equipment, maxI64), cr(cash, maxI64)), // investing out: NetChange -> 0
		entry(3, 170, dr(cash, 1), cr(sales, 1)),               // operating in: +1 -> overflow
	}
	assertDeriveErr(t, "Inflows column with NetChange in range", es, q1, policy(), 0, ErrOverflow)
}

// TestUnattributedOverflowsIndependentlyOfNetChange is the same structure for
// the residual accumulator. Under all-unresolved input Unattributed and
// NetChange are the same running sum, so this needs a RESOLVED entry in the
// middle to pull NetChange back while the residual keeps climbing.
func TestUnattributedOverflowsIndependentlyOfNetChange(t *testing.T) {
	es := []journal.Entry{
		// unresolved: Unattributed -> -maxI64, NetChange -> -maxI64
		entry(1, 110, dr(unmapped, maxI64), cr(cash, maxI64)),
		// resolved: NetChange -> 0, Unattributed untouched
		entry(2, 120, dr(cash, maxI64), cr(sales, maxI64)),
		// unresolved: Unattributed -> minI64, which IS representable
		entry(3, 130, dr(unmapped, 1), cr(cash, 1)),
		// unresolved: one past minI64 -> the residual's own guard refuses
		entry(4, 140, dr(unmapped, 1), cr(cash, 1)),
	}
	assertDeriveErr(t, "Unattributed with NetChange in range", es, q1, policy(), 0, ErrOverflow)

	// And the control: the same first three entries must SUCCEED, with the
	// residual sitting exactly on minI64. Without it the test above would
	// pass under an implementation that refused the third entry too, and the
	// boundary would be off by one with nothing to say so.
	rep, err := Derive(chart(), es[:3], q1, policy(), 0)
	if err != nil {
		t.Fatalf("three entries must be accepted: %v", err)
	}
	if rep.Unattributed != minI64 {
		t.Fatalf("Unattributed = %d, want minI64 = %d", rep.Unattributed, minI64)
	}
	if rep.NetChange != -1 {
		t.Fatalf("NetChange = %d, want -1", rep.NetChange)
	}
	// Reconciles must survive it: the lines sum to +maxI64 and the residual to
	// minI64, and checkedAdd accepts that pair.
	if !rep.Reconciles() {
		t.Fatalf("Reconciles() = false at the residual's extreme: %+v", rep)
	}
}

// TestMinI64IsReachableThroughTheOutflowAccumulator documents how the extreme
// negative is reached, since the obvious route -- a single posting of
// magnitude 2^63 -- does not exist in an int64.
func TestMinI64IsReachableThroughTheOutflowAccumulator(t *testing.T) {
	rep, err := Derive(chart(), []journal.Entry{
		entry(1, 150, dr(wages, maxI64), cr(cash, maxI64)),
	}, q1, policy(), 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if rep.NetChange != -maxI64 {
		t.Fatalf("NetChange = %d, want %d", rep.NetChange, -maxI64)
	}
	// One more unit of outflow is minI64 as a value and is refused, because
	// Outflows is the magnitude column and maxI64+1 is not representable.
	assertDeriveErr(t, "one past -maxI64", []journal.Entry{
		entry(1, 150, dr(wages, maxI64), cr(cash, maxI64)),
		entry(2, 160, dr(wages, 1), cr(cash, 1)),
	}, q1, policy(), 0, ErrOverflow)
	if minI64 != -maxI64-1 {
		t.Fatalf("minI64 is not -maxI64-1; the comment above is wrong")
	}
}

// --- The accessors and the enum discipline ------------------------------

func TestLineAccessorHasNoDefault(t *testing.T) {
	rep := mustDerive(t, nil, q1)
	for _, c := range []Category{Category(0), Category(4), Category(255)} {
		l, err := rep.Line(c)
		if err != ErrInvalidCategory {
			t.Fatalf("Line(%d): err = %v, want ErrInvalidCategory", c, err)
		}
		if l != (Line{}) {
			t.Fatalf("Line(%d) returned %+v beside the error, want the zero Line", c, l)
		}
	}
	for _, c := range []Category{CategoryOperating, CategoryInvesting, CategoryFinancing} {
		l := lineOf(t, rep, c)
		if l.Category != c {
			t.Fatalf("Line(%v).Category = %v", c, l.Category)
		}
	}

	// The `!c.Valid()` guard is NOT observable on a report from Derive, and
	// that is why this case is here. Derive emits exactly the three valid
	// categories, so an invalid argument falls through the scan and hits the
	// not-found return -- which carries the SAME error. Deleting the guard
	// entirely leaves every assertion above green (measured: the sabotage was
	// UNCAUGHT with this test passing). A hand-built Report is the only input
	// that separates them: Report can be built by hand, Reconciles is
	// documented as existing for exactly that reason, and a stored report
	// carrying a zero Category must not be readable back through Line.
	byHand := Report{Lines: []Line{
		{Category: Category(0), Inflows: 7},
		{Category: Category(4), Outflows: 9},
	}}
	for _, c := range []Category{Category(0), Category(4)} {
		l, err := byHand.Line(c)
		if err != ErrInvalidCategory {
			t.Fatalf("hand-built Line(%d): err = %v, want ErrInvalidCategory", c, err)
		}
		if l != (Line{}) {
			t.Fatalf("hand-built Line(%d) returned %+v, want the zero Line", c, l)
		}
	}
}

func TestCategoryZeroValueIsInvalid(t *testing.T) {
	var zero Category
	if zero.Valid() {
		t.Fatalf("the zero Category must be invalid, or a forgotten field becomes operating")
	}
	if zero.String() != "invalid" {
		t.Fatalf("zero Category String() = %q", zero.String())
	}
	if Category(4).Valid() || Category(255).Valid() {
		t.Fatalf("out-of-range categories must be invalid")
	}
	for c, want := range map[Category]string{
		CategoryOperating: "operating",
		CategoryInvesting: "investing",
		CategoryFinancing: "financing",
	} {
		if !c.Valid() {
			t.Fatalf("%d must be valid", c)
		}
		if c.String() != want {
			t.Fatalf("Category(%d).String() = %q, want %q", c, c.String(), want)
		}
	}
	if NumCategories != 3 {
		t.Fatalf("NumCategories = %d; the three constants and the length disagree", NumCategories)
	}
	if int(CategoryFinancing) != NumCategories {
		t.Fatalf("the last category is %d but NumCategories is %d, so Lines indexing breaks",
			CategoryFinancing, NumCategories)
	}
}

func TestReasonZeroValueIsInvalid(t *testing.T) {
	var zero Reason
	if zero.Valid() || zero.String() != "invalid" {
		t.Fatalf("the zero Reason must be invalid, got valid=%v %q", zero.Valid(), zero.String())
	}
	if Reason(4).Valid() {
		t.Fatalf("Reason(4) must be invalid")
	}
	for r, want := range map[Reason]string{
		ReasonConflict:   "conflict",
		ReasonUndeclared: "undeclared",
		ReasonUnbalanced: "unbalanced",
	} {
		if !r.Valid() || r.String() != want {
			t.Fatalf("Reason(%d): valid=%v String=%q, want valid %q", r, r.Valid(), r.String(), want)
		}
	}
}

// TestReconcilesOnAHandBuiltReport is why Reconciles is exported: a stored
// report must be checkable on the way back out, and the check must be able to
// FAIL or it is decoration.
func TestReconcilesOnAHandBuiltReport(t *testing.T) {
	good := Report{
		Lines: []Line{
			{Category: CategoryOperating, Inflows: 100},
			{Category: CategoryInvesting, Outflows: 40},
			{Category: CategoryFinancing},
		},
		NetChange:    60,
		Unattributed: 0,
	}
	if !good.Reconciles() {
		t.Fatalf("a consistent hand-built report must reconcile: %+v", good)
	}
	bad := good
	bad.NetChange = 61
	if bad.Reconciles() {
		t.Fatalf("Reconciles must be able to fail")
	}
	withResidual := good
	withResidual.Unattributed = 10
	withResidual.NetChange = 70
	if !withResidual.Reconciles() {
		t.Fatalf("the residual must count toward NetChange: %+v", withResidual)
	}
	// An overflowing hand-built report reconciles to false rather than
	// wrapping, which is the documented behaviour of the checked sum.
	over := Report{
		Lines: []Line{
			{Category: CategoryOperating, Inflows: maxI64},
			{Category: CategoryInvesting, Inflows: maxI64},
			{Category: CategoryFinancing},
		},
		NetChange: -2,
	}
	if over.Reconciles() {
		t.Fatalf("an overflowing sum must not wrap into agreement")
	}

	// The case above does NOT cover discarding the `ok`, and the reason is
	// worth stating because the fixture looks like it should. checkedAdd
	// returns `0, false` on overflow -- not the wrapped sum -- so a
	// Reconciles that ignored the flag would not wrap into agreement, it
	// would RESET the running total to zero and carry on. maxI64 + maxI64
	// wraps to -2, which is why NetChange is -2 above; but the value actually
	// assigned is 0, the final comparison is 0 == -2, and the test passes for
	// a reason unrelated to the guard it names. Measured: deleting the guard
	// left this test green.
	//
	// So the fixture has to land the ZEROED partial sum exactly on NetChange.
	// The third line is added after the reset, so a Reconciles that swallowed
	// the overflow reports 50 == 50 and agrees -- while the real one refuses
	// at the second line and never reaches the third.
	zeroed := Report{
		Lines: []Line{
			{Category: CategoryOperating, Inflows: maxI64},
			{Category: CategoryInvesting, Inflows: maxI64},
			{Category: CategoryFinancing, Inflows: 50},
		},
		NetChange: 50,
	}
	if zeroed.Reconciles() {
		t.Fatalf("an overflow must refuse, not reset the running total and agree")
	}

	// A negative column is refused before it is summed, because Net() wraps
	// on one and checkedAdd cannot see the wrap: by the time the sum runs,
	// minI64 is an ordinary in-range value and every add is honest. Without
	// the guard this report RECONCILES -- an audit of this package found
	// exactly that -- while its operating line advertises an inflow of
	// maxI64. Agreeing is worse than disagreeing here, because Reconciles is
	// the one check a consumer storing a hand-built Report is told to trust.
	//
	// Both columns, and on a line that is NOT the one carrying the wrap for
	// the second case, so the guard is asserted as "refuses any negative
	// column" rather than "refuses the one that happens to wrap".
	wrapping := Report{
		Lines: []Line{
			{Category: CategoryOperating, Inflows: maxI64, Outflows: -1},
			{Category: CategoryInvesting},
			{Category: CategoryFinancing},
		},
		NetChange: minI64,
	}
	if wrapping.Reconciles() {
		t.Fatalf("a wrapped Net() must not reconcile: Lines[0].Net() = %d", wrapping.Lines[0].Net())
	}
	negInflow := Report{
		Lines: []Line{
			{Category: CategoryOperating, Inflows: 100},
			{Category: CategoryInvesting, Inflows: -40},
			{Category: CategoryFinancing},
		},
		NetChange: 60,
	}
	if negInflow.Reconciles() {
		t.Fatalf("a negative Inflows must be refused even when the arithmetic happens to add up")
	}
}

// TestNetOnAHandBuiltLineIsTheDocumentedCaveat asserts the one way Net() can
// wrap, so the doc comment's claim is checked rather than trusted.
func TestNetOnAHandBuiltLineIsTheDocumentedCaveat(t *testing.T) {
	ok := Line{Inflows: maxI64, Outflows: maxI64}
	if ok.Net() != 0 {
		t.Fatalf("two maximal non-negative columns must net to 0, got %d", ok.Net())
	}
	hi := Line{Inflows: maxI64}
	if hi.Net() != maxI64 {
		t.Fatalf("Net() = %d, want maxI64", hi.Net())
	}
	lo := Line{Outflows: maxI64}
	if lo.Net() != -maxI64 {
		t.Fatalf("Net() = %d, want -maxI64", lo.Net())
	}
	// The wrap, and it needs a NEGATIVE column -- which Derive never produces.
	wrapped := Line{Inflows: maxI64, Outflows: -1}
	if wrapped.Net() != minI64 {
		t.Fatalf("the documented wrap did not occur: Net() = %d", wrapped.Net())
	}
}

// --- The bounds are inherited by reference, not restated ----------------

func TestBoundsAgreeWithTheUpstreamPackages(t *testing.T) {
	if MaxAccounts != periods.MaxAccounts {
		t.Fatalf("MaxAccounts = %d, periods = %d", MaxAccounts, periods.MaxAccounts)
	}
	if MaxEntries != periods.MaxEntries {
		t.Fatalf("MaxEntries = %d, periods = %d", MaxEntries, periods.MaxEntries)
	}
	// The reason the inheritance matters: a chart this package accepts must be
	// one periods accepts, since a caller feeds the same window to both.
	if MaxAccounts > periods.MaxAccounts || MaxEntries > periods.MaxEntries {
		t.Fatalf("this package would accept input periods refuses")
	}
}

// TestReconciliationAgainstPeriodsIsArithmeticOnly is the package doc's
// sharpest limitation, asserted rather than merely written: the two packages
// agree on the cash movement even when every flow is filed under the wrong
// category. The agreement is the self-check; it is not validation.
func TestReconciliationAgainstPeriodsIsArithmeticOnly(t *testing.T) {
	es := []journal.Entry{
		entry(1, 110, dr(cash, 1000), cr(capital, 1000)),
		entry(2, 120, dr(wages, 300), cr(cash, 300)),
		entry(3, 130, dr(equipment, 200), cr(bank, 200)),
	}

	// A deliberately WRONG policy: everything financing.
	wrong := Policy{Cash: []string{cash, bank}}
	for _, r := range policy().Rules {
		wrong.Rules = append(wrong.Rules, Classification{Code: r.Code, Category: CategoryFinancing})
	}
	rep, err := Derive(chart(), es, q1, wrong, 0)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if !rep.Complete() {
		t.Fatalf("the wrong policy is total, so the report must be complete: %+v", rep.Unresolved)
	}

	pr, err := periods.Derive(chart(), es, q1)
	if err != nil {
		t.Fatalf("periods.Derive: %v", err)
	}
	movement := int64(0)
	for _, a := range pr.Activity {
		if a.Code == cash || a.Code == bank {
			movement += a.Debits - a.Credits
		}
	}
	if movement != rep.NetChange {
		t.Fatalf("periods cash movement %d != cashflow NetChange %d", movement, rep.NetChange)
	}
	// And the wrongness the reconciliation cannot see.
	assertLine(t, rep, CategoryFinancing, 1000, 500, 3)
	assertLine(t, rep, CategoryOperating, 0, 0, 0)
	assertLine(t, rep, CategoryInvesting, 0, 0, 0)
}

// --- Every returned slice is fresh ---------------------------------------

// TestReturnedSlicesAreFreshPerCall asserts the documented ownership claim.
// Two reports from one call site must not share backing arrays, or a caller
// storing both finds the first mutated.
func TestReturnedSlicesAreFreshPerCall(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(unmapped, 100), cr(cash, 100)),
		entry(2, 160, dr(bank, 50), cr(cash, 50)),
	}
	a := mustDerive(t, es, q1)
	b := mustDerive(t, es, q1)

	a.Lines[0].Inflows = 12345
	a.NetZero[0] = 999
	a.Unresolved[0].EntryID = 888
	a.Unresolved[0].Codes[0] = "mutated"

	if b.Lines[0].Inflows != 0 {
		t.Fatalf("Lines are shared across calls: b = %+v", b.Lines[0])
	}
	if b.NetZero[0] != 2 {
		t.Fatalf("NetZero is shared across calls: b = %v", b.NetZero)
	}
	if b.Unresolved[0].EntryID != 1 {
		t.Fatalf("Unresolved is shared across calls: b = %+v", b.Unresolved[0])
	}
	if b.Unresolved[0].Codes[0] != unmapped {
		t.Fatalf("Codes is shared across calls: b = %v", b.Unresolved[0].Codes)
	}
}

// TestDeriveDoesNotMutateItsInputs covers the other direction: the chart, the
// entry slice and the policy slices must come back unchanged, because a caller
// deriving two windows from one book passes the same slices twice.
func TestDeriveDoesNotMutateItsInputs(t *testing.T) {
	ch := chart()
	p := policy()
	es := []journal.Entry{
		entry(1, 150, dr(inventory, 100), cr(cash, 60), cr(payable, 40)),
	}
	before := len(ch)
	if _, err := Derive(ch, es, q1, p, 0); err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if len(ch) != before {
		t.Fatalf("the chart's length changed")
	}
	for i, a := range chart() {
		if ch[i] != a {
			t.Fatalf("chart[%d] mutated: %+v want %+v", i, ch[i], a)
		}
	}
	for i, r := range policy().Rules {
		if p.Rules[i] != r {
			t.Fatalf("policy rule %d mutated: %+v want %+v", i, p.Rules[i], r)
		}
	}
	for i, c := range policy().Cash {
		if p.Cash[i] != c {
			t.Fatalf("policy cash %d mutated: %q want %q", i, p.Cash[i], c)
		}
	}
	if len(es[0].Postings) != 3 {
		t.Fatalf("the entry's postings were mutated")
	}
}

// --- The binary searches, which the ordering preconditions license -------

// TestBinarySearchesFindEveryCodeIncludingTheEdges would pass vacuously under
// a linear scan, and that is fine: what it guards is a binary search that is
// correct in the middle and wrong at an end, which is the way they break.
func TestBinarySearchesFindEveryCodeIncludingTheEdges(t *testing.T) {
	ch := chart()
	for _, a := range ch {
		k, found := kindOf(ch, a.Code)
		if !found || k != a.Kind {
			t.Fatalf("kindOf(%q) = %v,%v want %v,true", a.Code, k, found, a.Kind)
		}
		if !inChart(ch, a.Code) {
			t.Fatalf("inChart(%q) = false", a.Code)
		}
	}
	for _, miss := range []string{"", "0", "0999", "1005", "9999", "zzzz"} {
		if _, found := kindOf(ch, miss); found {
			t.Fatalf("kindOf(%q) found a code that is not there", miss)
		}
	}
	if _, found := kindOf(nil, cash); found {
		t.Fatalf("kindOf over a nil chart found something")
	}

	p := policy()
	for _, c := range p.Cash {
		if !isCash(p.Cash, c) {
			t.Fatalf("isCash(%q) = false", c)
		}
	}
	for _, c := range []string{"", "0", vault, ar, unmapped, "zzzz"} {
		if isCash(p.Cash, c) {
			t.Fatalf("isCash(%q) = true", c)
		}
	}
	if isCash(nil, cash) {
		t.Fatalf("isCash over a nil slice returned true")
	}

	for _, r := range p.Rules {
		got, found := ruleFor(p.Rules, r.Code)
		if !found || got != r.Category {
			t.Fatalf("ruleFor(%q) = %v,%v want %v,true", r.Code, got, found, r.Category)
		}
	}
	for _, c := range []string{"", cash, bank, unmapped, "zzzz"} {
		if _, found := ruleFor(p.Rules, c); found {
			t.Fatalf("ruleFor(%q) found a rule that is not there", c)
		}
	}
	if _, found := ruleFor(nil, ar); found {
		t.Fatalf("ruleFor over a nil slice found something")
	}
}

func TestCheckedAddRefusesExactlyTheOverflows(t *testing.T) {
	cases := []struct {
		a, b int64
		ok   bool
		want int64
	}{
		{0, 0, true, 0},
		{maxI64, 0, true, maxI64},
		{minI64, 0, true, minI64},
		{maxI64, -1, true, maxI64 - 1},
		{minI64, 1, true, minI64 + 1},
		{maxI64, maxI64, false, 0},
		{minI64, minI64, false, 0},
		{maxI64, 1, false, 0},
		{minI64, -1, false, 0},
		{maxI64 / 2, maxI64 / 2, true, maxI64 - 1},
		{-1, 1, true, 0},
		{minI64 + 1, -1, true, minI64},
	}
	for _, c := range cases {
		got, ok := checkedAdd(c.a, c.b)
		if ok != c.ok || got != c.want {
			t.Fatalf("checkedAdd(%d,%d) = %d,%v want %d,%v", c.a, c.b, got, ok, c.want, c.ok)
		}
	}
}

func TestSortedCategoriesIsAscendingAndFresh(t *testing.T) {
	in := []Category{CategoryFinancing, CategoryOperating, CategoryInvesting}
	out := sortedCategories(in)
	for i, want := range []Category{CategoryOperating, CategoryInvesting, CategoryFinancing} {
		if out[i] != want {
			t.Fatalf("sortedCategories = %v", out)
		}
	}
	out[0] = CategoryFinancing
	if in[0] != CategoryFinancing || in[1] != CategoryOperating {
		t.Fatalf("sortedCategories aliased its input: %v", in)
	}
	if got := sortedCategories(nil); len(got) != 0 || got == nil {
		t.Fatalf("sortedCategories(nil) = %v, want an empty non-nil slice", got)
	}
	// A duplicate in the input collapses, since the result is a SET.
	if got := sortedCategories([]Category{CategoryOperating, CategoryOperating}); len(got) != 1 {
		t.Fatalf("sortedCategories did not dedupe: %v", got)
	}
}

// --- A real Book, to prove the preconditions are journal's guarantees ----

func newBook(t *testing.T) *journal.Book {
	t.Helper()
	b, err := journal.New(64, 1024)
	if err != nil {
		t.Fatalf("journal.New: %v", err)
	}
	for _, a := range chart() {
		if err := b.Open(a.Code, a.Name, a.Kind); err != nil {
			t.Fatalf("Open(%q): %v", a.Code, err)
		}
	}
	return b
}

// TestAgainstARealBook is the test that proves Derive's preconditions are the
// ones journal actually guarantees, rather than ones only a hand-built slice
// can meet. Every other test in this file builds its entries by hand.
func TestAgainstARealBook(t *testing.T) {
	b := newBook(t)
	post := func(at int64, memo string, ps ...journal.Posting) {
		t.Helper()
		if _, err := b.Post(at, memo, ps); err != nil {
			t.Fatalf("Post(%s): %v", memo, err)
		}
	}
	post(110, "capital in", dr(cash, 10000), cr(capital, 10000))
	post(120, "credit sale", dr(ar, 4000), cr(sales, 4000))
	post(130, "collection", dr(cash, 2500), cr(ar, 2500))
	post(140, "part-paid stock", dr(inventory, 1000), cr(cash, 600), cr(payable, 400))
	post(150, "buy kit", dr(equipment, 3000), cr(bank, 3000))
	post(160, "sweep to bank", dr(bank, 5000), cr(cash, 5000))
	post(170, "wages", dr(wages, 800), cr(cash, 800))

	es := make([]journal.Entry, 0, b.EntryCount())
	for id := uint64(1); id <= uint64(b.EntryCount()); id++ {
		e, found := b.Entry(id)
		if !found {
			t.Fatalf("Entry(%d): not found", id)
		}
		es = append(es, e)
	}

	// The bank is overdrawn here on its own, which is why the cash position is
	// the SUM over declared cash accounts and not any one account's balance.
	rep, err := Derive(chart(), es, q1, policy(), 0)
	if err != nil {
		t.Fatalf("Derive over a real book: %v", err)
	}
	assertInvariants(t, rep)

	if rep.Entries != 7 {
		t.Fatalf("Entries = %d, want 7", rep.Entries)
	}
	// The credit sale moved no cash.
	if rep.CashEntries != 6 {
		t.Fatalf("CashEntries = %d, want 6", rep.CashEntries)
	}
	// The sweep is cash-to-cash.
	if len(rep.NetZero) != 1 || rep.NetZero[0] != 6 {
		t.Fatalf("NetZero = %v, want [6]", rep.NetZero)
	}
	if !rep.Complete() {
		t.Fatalf("this policy covers every account used: %+v", rep.Unresolved)
	}

	assertLine(t, rep, CategoryOperating, 2500, 1400, 3) // 2500 in; 600+800 out
	assertLine(t, rep, CategoryInvesting, 0, 3000, 1)
	assertLine(t, rep, CategoryFinancing, 10000, 0, 1)

	if rep.NetChange != 8100 { // 10000 + 2500 - 600 - 3000 - 800
		t.Fatalf("NetChange = %d, want 8100", rep.NetChange)
	}

	// The book's own figure for the two cash accounts, as the control.
	position := int64(0)
	for _, code := range policy().Cash {
		a, found := b.Account(code)
		if !found {
			t.Fatalf("Account(%q): not found", code)
		}
		position += a.Balance()
	}
	if position != rep.Closing {
		t.Fatalf("the book's cash position %d != Closing %d", position, rep.Closing)
	}
}

// TestARealBooksEntriesAreAlreadySortedAndBalanced states the two
// preconditions this package re-checks and journal already guarantees, so a
// later reader can see which checks are belt-and-braces and which are load-
// bearing for a hand-built slice.
func TestARealBooksEntriesAreAlreadySortedAndBalanced(t *testing.T) {
	b := newBook(t)
	for i := 0; i < 5; i++ {
		if _, err := b.Post(int64(110+i), "e", []journal.Posting{
			dr(cash, 10), cr(capital, 10),
		}); err != nil {
			t.Fatalf("Post: %v", err)
		}
	}
	prev := uint64(0)
	for id := uint64(1); id <= uint64(b.EntryCount()); id++ {
		e, found := b.Entry(id)
		if !found {
			t.Fatalf("Entry(%d): not found", id)
		}
		if e.ID <= prev {
			t.Fatalf("journal emitted non-ascending IDs: %d after %d", e.ID, prev)
		}
		prev = e.ID
		d, c := int64(0), int64(0)
		for _, p := range e.Postings {
			if p.Amount <= 0 || !p.Side.Valid() {
				t.Fatalf("journal emitted an invalid posting: %+v", p)
			}
			if p.Side == journal.Debit {
				d += p.Amount
			} else {
				c += p.Amount
			}
		}
		if d != c {
			t.Fatalf("journal emitted an unbalanced entry: %d vs %d", d, c)
		}
	}
}
