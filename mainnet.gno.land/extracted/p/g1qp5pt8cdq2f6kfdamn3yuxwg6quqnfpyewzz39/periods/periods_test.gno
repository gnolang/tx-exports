package periods

import (
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/statements"
)

// Three disciplines run through this file, and each one exists because the
// obvious test of the corresponding claim passes vacuously.
//
// First, "this package produces the period figure" is the whole reason it
// exists, and a test that posts inside one window and reads the total back
// proves nothing: over a book whose every entry falls in the window, the
// period figure and the cumulative figure are the same number, so such a test
// passes under an implementation that ignores the window entirely.
// TestPeriodDiffersFromCumulative and TestTilingWindowsSumToTheWhole are the
// two forms that cannot: the first asserts the two figures DISAGREE on a book
// built so they must, holding statements.Derive beside Derive as the control;
// the second asserts that two tiling windows RECOVER the whole, which fails
// under both an off-by-one boundary and a dropped window check.
//
// Second, the closed-open window is the package's load-bearing convention and
// a single report cannot reveal a boundary error. Every boundary is therefore
// asserted on BOTH sides -- Contains at From and at Until, an entry dated
// exactly at Until excluded, an entry dated exactly at From included -- and
// the tiling test is the end-to-end form of the same claim.
//
// Third, the posting content checks are documented as WINDOW-SCOPED while the
// postings-per-entry cap is documented as GLOBAL. Those are two opposite
// claims about the same loop, so each is asserted in its POSITIVE form: an
// out-of-window entry carrying an unknown code and a malformed posting must
// NOT error, and an out-of-window entry with 65 postings MUST. A test that
// only ever feeds in-window garbage cannot tell the two apart.

const maxI64 int64 = 9223372036854775807

// minI64 is not -maxI64, and that asymmetry is what ClosingEntry's magnitude
// call has to defend against. How it is REACHED is the correction that
// ErrNegativeColumns forced on this comment, and it is worth stating because
// the obvious route is now closed:
//
// it used to say minI64 arrives "through a hand-built Report", which was true
// of a NEGATIVE column, and a negative column is now refused outright. With
// both columns non-negative no single row's Movement can be minI64 at all
// (Credits-Debits = minI64 needs Debits >= 2^63, which no int64 holds), so the
// per-row magnitude branch is unreachable and is documented as such in source.
// The reachable door is the NET accumulator: two expense rows of movement 1
// and maxI64 give 0-1-maxI64 = minI64, which checkedSub accepts because it is
// a representable value, and magnitude then refuses.
const minI64 int64 = -9223372036854775808

const (
	cash     = "1000"
	ar       = "1100"
	payable  = "2000"
	capital  = "3000"
	retained = "3100"
	sales    = "4000"
	rent     = "5000"
	wages    = "5100"
)

// q1 and q2 tile: q1.Until == q2.From. Nothing in the package knows what the
// unit is, and these are deliberately not timestamps.
var (
	q1    = Window{From: 100, Until: 200}
	q2    = Window{From: 200, Until: 300}
	whole = Window{From: 100, Until: 300}
)

// chart is the eight-account chart, in the strictly ascending Code order
// Derive requires. Debits and Credits are left zero on purpose: Derive is
// documented as not reading them, and a chart carrying cumulative columns
// would let a test pass by reading the wrong field.
func chart() []journal.Account {
	return []journal.Account{
		{Code: cash, Name: "Cash", Kind: journal.Asset},
		{Code: ar, Name: "Receivable", Kind: journal.Asset},
		{Code: payable, Name: "Payable", Kind: journal.Liability},
		{Code: capital, Name: "Capital", Kind: journal.Equity},
		{Code: retained, Name: "Retained", Kind: journal.Equity},
		{Code: sales, Name: "Sales", Kind: journal.Revenue},
		{Code: rent, Name: "Rent", Kind: journal.Expense},
		{Code: wages, Name: "Wages", Kind: journal.Expense},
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

func reversal(id uint64, at int64, of uint64, ps ...journal.Posting) journal.Entry {
	return journal.Entry{ID: id, At: at, ReversalOf: of, Postings: ps}
}

func mustDerive(t *testing.T, entries []journal.Entry, w Window) Report {
	t.Helper()
	rep, err := Derive(chart(), entries, w)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	return rep
}

// assertDeriveErr asserts both halves of the contract: the named error, and
// the zero Report that goes with it. A caller ignoring the error must read
// zeros rather than a half-summed period, and only the second assertion
// covers that.
func assertDeriveErr(t *testing.T, label string, entries []journal.Entry, w Window, want error) {
	t.Helper()
	rep, err := Derive(chart(), entries, w)
	if err != want {
		t.Fatalf("%s: error = %v, want %v", label, err, want)
	}
	if rep.Entries != 0 || len(rep.Activity) != 0 || rep.PeriodNet != 0 ||
		rep.FirstID != 0 || rep.LastID != 0 || rep.Reversals != 0 ||
		len(rep.CrossWindowReversals) != 0 || len(rep.UnresolvedReversals) != 0 {
		t.Fatalf("%s: want the zero Report on error, got %+v", label, rep)
	}
}

func rowOf(t *testing.T, rep Report, code string) Activity {
	t.Helper()
	for _, a := range rep.Activity {
		if a.Code == code {
			return a
		}
	}
	t.Fatalf("no Activity row for %q in %+v", code, rep.Activity)
	return Activity{}
}

func hasRow(rep Report, code string) bool {
	for _, a := range rep.Activity {
		if a.Code == code {
			return true
		}
	}
	return false
}

// newBook opens the eight-account chart on a real Book. The book tests are
// the ones that prove Derive's preconditions are the ones journal actually
// guarantees, rather than preconditions only a hand-built slice can meet.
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

func bookChart(b *journal.Book) []journal.Account {
	out := []journal.Account{}
	b.IterateAccounts(func(a journal.Account) bool {
		out = append(out, a)
		return false
	})
	return out
}

func bookEntries(b *journal.Book) []journal.Entry {
	out := []journal.Entry{}
	b.IterateEntries(func(e journal.Entry) bool {
		out = append(out, e)
		return false
	})
	return out
}

func mustPost(t *testing.T, b *journal.Book, at int64, memo string, ps ...journal.Posting) uint64 {
	t.Helper()
	id, err := b.Post(at, memo, ps)
	if err != nil {
		t.Fatalf("Post(%d, %q): %v", at, memo, err)
	}
	return id
}

func mustPanicWith(t *testing.T, want string, fn func()) {
	t.Helper()
	// recover() is the right family here: a /p/ function called from a /p/
	// test crosses no realm boundary, so Aborts* would not see the panic at
	// all.
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q, got none", want)
		}
		if err, ok := r.(error); !ok || err.Error() != want {
			t.Fatalf("panic = %v, want %q", r, want)
		}
	}()
	fn()
}

// ---------------------------------------------------------------- Window

func TestWindowValid(t *testing.T) {
	cases := []struct {
		w    Window
		want bool
	}{
		{Window{From: 0, Until: 1}, true},
		{Window{From: 100, Until: 200}, true},
		{Window{From: 0, Until: 0}, false},     // empty is not a period
		{Window{From: 5, Until: 5}, false},     // ditto, away from zero
		{Window{From: 200, Until: 100}, false}, // inverted
		{Window{From: -1, Until: 100}, false},  // journal's At is non-negative
		{Window{From: -2, Until: -1}, false},
	}
	for _, c := range cases {
		if got := c.w.Valid(); got != c.want {
			t.Fatalf("Window{%d,%d}.Valid() = %v, want %v", c.w.From, c.w.Until, got, c.want)
		}
	}
}

// TestWindowContainsIsClosedOpen asserts BOTH boundaries, which is the only
// form that distinguishes half-open from closed-closed and from open-closed.
func TestWindowContainsIsClosedOpen(t *testing.T) {
	w := Window{From: 100, Until: 200}
	cases := []struct {
		at   int64
		want bool
	}{
		{99, false},
		{100, true}, // From is IN
		{101, true},
		{199, true},
		{200, false}, // Until is OUT
		{201, false},
		{0, false},
	}
	for _, c := range cases {
		if got := w.Contains(c.at); got != c.want {
			t.Fatalf("Contains(%d) = %v, want %v", c.at, got, c.want)
		}
	}
}

func TestWindowTiles(t *testing.T) {
	cases := []struct {
		label string
		a, b  Window
		want  bool
	}{
		{"abutting", Window{100, 200}, Window{200, 300}, true},
		{"gap", Window{100, 200}, Window{201, 300}, false},
		{"overlap", Window{100, 200}, Window{150, 300}, false},
		{"reversed", Window{200, 300}, Window{100, 200}, false},
		{"self", Window{100, 200}, Window{100, 200}, false},
		{"next invalid", Window{100, 200}, Window{200, 200}, false},
		{"w invalid", Window{200, 200}, Window{200, 300}, false},
		{"both invalid", Window{5, 5}, Window{5, 5}, false},
	}
	for _, c := range cases {
		if got := c.a.Tiles(c.b); got != c.want {
			t.Fatalf("%s: Tiles = %v, want %v", c.label, got, c.want)
		}
	}
}

// ------------------------------------------------- Derive: preconditions

func TestDeriveRejectsAnInvalidWindow(t *testing.T) {
	es := []journal.Entry{entry(1, 150, dr(cash, 10), cr(sales, 10))}
	assertDeriveErr(t, "empty", es, Window{From: 100, Until: 100}, ErrInvalidWindow)
	assertDeriveErr(t, "inverted", es, Window{From: 200, Until: 100}, ErrInvalidWindow)
	assertDeriveErr(t, "negative From", es, Window{From: -1, Until: 100}, ErrInvalidWindow)
}

func TestDeriveRejectsAnUnorderedChart(t *testing.T) {
	cases := []struct {
		label string
		rows  []journal.Account
	}{
		{"descending", []journal.Account{
			{Code: sales, Kind: journal.Revenue},
			{Code: cash, Kind: journal.Asset},
		}},
		{"duplicate code", []journal.Account{
			{Code: cash, Kind: journal.Asset},
			{Code: cash, Kind: journal.Asset},
		}},
		// An empty first code fails the ascending test on its own, prev
		// starting at "". There is no special case for it and this is the
		// test that would catch one being added.
		{"empty first code", []journal.Account{
			{Code: "", Kind: journal.Asset},
			{Code: cash, Kind: journal.Asset},
		}},
		{"empty code later", []journal.Account{
			{Code: cash, Kind: journal.Asset},
			{Code: "", Kind: journal.Asset},
		}},
	}
	for _, c := range cases {
		rep, err := Derive(c.rows, nil, q1)
		if err != ErrChartNotOrdered {
			t.Fatalf("%s: error = %v, want ErrChartNotOrdered", c.label, err)
		}
		if rep.Entries != 0 || len(rep.Activity) != 0 {
			t.Fatalf("%s: want the zero Report, got %+v", c.label, rep)
		}
	}
}

func TestDeriveRejectsUnorderedEntries(t *testing.T) {
	cases := []struct {
		label   string
		entries []journal.Entry
	}{
		{"descending", []journal.Entry{entry(2, 150), entry(1, 150)}},
		{"duplicate ID", []journal.Entry{entry(1, 150), entry(1, 150)}},
		// ID 0 is ReversalOf's sentinel, so the ascending-ID precondition
		// excludes it for free. This is the test that records that.
		{"zero ID first", []journal.Entry{entry(0, 150), entry(1, 150)}},
		{"zero ID alone", []journal.Entry{entry(0, 150)}},
		{"zero ID later", []journal.Entry{entry(1, 150), entry(0, 150)}},
	}
	for _, c := range cases {
		assertDeriveErr(t, c.label, c.entries, q1, ErrEntriesNotOrdered)
	}
}

// TestDeriveOrderPreconditionsHoldOverTheWholeSliceFirst is the test for the
// repair that moved both pre-passes ahead of every figure. Under the earlier
// shape the ordering was validated only as far as the walk had reached, so a
// slice that is ordered up to the first in-window entry and broken after it
// would have been accepted -- and indexOfID would have binary-searched it.
func TestDeriveOrderPreconditionsHoldOverTheWholeSliceFirst(t *testing.T) {
	// Entry 1 is in-window and well-formed; the break is AFTER it, and
	// outside the window besides. Both facts would have hidden it.
	es := []journal.Entry{
		entry(1, 150, dr(cash, 10), cr(sales, 10)),
		entry(9, 250),
		entry(4, 260),
	}
	assertDeriveErr(t, "break after the window", es, q1, ErrEntriesNotOrdered)
}

func TestDeriveRejectsAnInvalidKind(t *testing.T) {
	for _, k := range []journal.Kind{journal.Kind(0), journal.Kind(6), journal.Kind(255)} {
		rows := []journal.Account{{Code: cash, Kind: k}}
		rep, err := Derive(rows, nil, q1)
		if err != ErrInvalidKind {
			t.Fatalf("Kind(%d): error = %v, want ErrInvalidKind", uint8(k), err)
		}
		if len(rep.Activity) != 0 {
			t.Fatalf("Kind(%d): want the zero Report, got %+v", uint8(k), rep)
		}
	}
}

func TestDeriveRejectsTooManyAccounts(t *testing.T) {
	// The length cap is checked before the ordering pass, so these rows need
	// not be ordered -- which is also what keeps this test cheap.
	rows := make([]journal.Account, MaxAccounts+1)
	if _, err := Derive(rows, nil, q1); err != ErrTooManyAccounts {
		t.Fatalf("error = %v, want ErrTooManyAccounts", err)
	}
	// And the boundary is not off by one: MaxAccounts rows, ordered, pass.
	ok := make([]journal.Account, 0, 4)
	for _, a := range chart() {
		ok = append(ok, a)
	}
	if _, err := Derive(ok, nil, q1); err != nil {
		t.Fatalf("a chart within the cap: %v", err)
	}
}

func TestDeriveRejectsTooManyEntries(t *testing.T) {
	es := make([]journal.Entry, MaxEntries+1)
	if _, err := Derive(chart(), es, q1); err != ErrTooManyEntries {
		t.Fatalf("error = %v, want ErrTooManyEntries", err)
	}
}

// TestPostingsCapIsGlobalNotWindowScoped is the positive form of the
// documented asymmetry. The over-long entry is dated OUTSIDE the window, so
// no figure in the report depends on it -- and it must still be refused,
// because that cap is what makes MaxEntries' cost ceiling a bound.
func TestPostingsCapIsGlobalNotWindowScoped(t *testing.T) {
	ps := []journal.Posting{}
	for i := 0; i <= journal.MaxPostingsPerEntry; i++ {
		ps = append(ps, dr(cash, 1))
	}
	if len(ps) != journal.MaxPostingsPerEntry+1 {
		t.Fatalf("precondition lost: built %d postings", len(ps))
	}
	es := []journal.Entry{
		entry(1, 150, dr(cash, 10), cr(sales, 10)),
		{ID: 2, At: 50, Postings: ps}, // At=50 is before q1.From
	}
	assertDeriveErr(t, "out-of-window over-long entry", es, q1, ErrTooManyPostings)

	// Exactly at the cap, out of window, is accepted.
	atCap := ps[:journal.MaxPostingsPerEntry]
	es[1] = journal.Entry{ID: 2, At: 50, Postings: atCap}
	if _, err := Derive(chart(), es, q1); err != nil {
		t.Fatalf("an entry exactly at the cap: %v", err)
	}
}

// TestPostingContentChecksAreWindowScoped is the other half, and it is a
// POSITIVE assertion: an out-of-window entry whose postings are malformed AND
// name an absent code must produce no error, because no figure depends on
// them. A test that only fed in-window garbage could not distinguish this
// implementation from one that content-checks everything.
func TestPostingContentChecksAreWindowScoped(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 10), cr(sales, 10)),
		entry(2, 50,
			journal.Posting{Account: "9999", Side: journal.Side(0), Amount: -5},
			journal.Posting{Account: "", Side: journal.Side(7), Amount: 0},
		),
		entry(3, 400, journal.Posting{Account: "nope", Side: journal.Debit, Amount: 1}),
	}
	rep := mustDerive(t, es, q1)
	if rep.Entries != 1 || rep.FirstID != 1 || rep.LastID != 1 {
		t.Fatalf("out-of-window entries leaked into the figures: %+v", rep)
	}
	if len(rep.Activity) != 2 {
		t.Fatalf("Activity = %+v, want exactly cash and sales", rep.Activity)
	}
}

func TestDeriveRejectsAnInvalidInWindowPosting(t *testing.T) {
	cases := []struct {
		label string
		p     journal.Posting
	}{
		{"zero side", journal.Posting{Account: cash, Side: journal.Side(0), Amount: 10}},
		{"side 3", journal.Posting{Account: cash, Side: journal.Side(3), Amount: 10}},
		{"zero amount", journal.Posting{Account: cash, Side: journal.Debit, Amount: 0}},
		{"negative amount", journal.Posting{Account: cash, Side: journal.Debit, Amount: -10}},
		{"negative credit", journal.Posting{Account: sales, Side: journal.Credit, Amount: -1}},
	}
	for _, c := range cases {
		assertDeriveErr(t, c.label, []journal.Entry{entry(1, 150, c.p)}, q1, ErrInvalidPosting)
	}
}

func TestDeriveRejectsAnUnknownInWindowCode(t *testing.T) {
	cases := []string{"9999", "", "0999", "5101"}
	for _, code := range cases {
		es := []journal.Entry{entry(1, 150, dr(code, 10))}
		assertDeriveErr(t, "code "+code, es, q1, ErrUnknownAccount)
	}
}

// ----------------------------------------------------- Derive: the figures

// TestDeriveEmitsChartOrderAndOmitsUntouchedAccounts covers the two claims
// the Activity doc makes: chart order with no sort, and an untouched account
// ABSENT rather than present as a zero row.
func TestDeriveEmitsChartOrderAndOmitsUntouchedAccounts(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(rent, 400), cr(cash, 400)),
		entry(2, 160, dr(cash, 1000), cr(sales, 1000)),
	}
	rep := mustDerive(t, es, q1)

	want := []string{cash, sales, rent} // ascending Code, which is chart order
	if len(rep.Activity) != len(want) {
		t.Fatalf("Activity = %+v, want %d rows", rep.Activity, len(want))
	}
	for i, code := range want {
		if rep.Activity[i].Code != code {
			t.Fatalf("Activity[%d].Code = %q, want %q (chart order)", i, rep.Activity[i].Code, code)
		}
	}
	for _, code := range []string{ar, payable, capital, retained, wages} {
		if hasRow(rep, code) {
			t.Fatalf("%q was never posted to and must be ABSENT, not a zero row", code)
		}
	}
	// Name travels with the row; the chart is the only place it exists.
	if rowOf(t, rep, cash).Name != "Cash" {
		t.Fatalf("Name = %q, want Cash", rowOf(t, rep, cash).Name)
	}
	// Both sides of one account accumulate separately.
	c := rowOf(t, rep, cash)
	if c.Debits != 1000 || c.Credits != 400 {
		t.Fatalf("cash = %+v, want Debits 1000 Credits 400", c)
	}
	if c.Movement() != 600 || c.RawDelta() != 600 {
		t.Fatalf("cash Movement/RawDelta = %d/%d, want 600/600", c.Movement(), c.RawDelta())
	}
}

// TestPeriodDiffersFromCumulative is the decisive test for this package's
// reason to exist. statements.Derive stands beside it as the control: over a
// book with activity in both quarters, the cumulative figure and the Q2
// period figure MUST differ, and an implementation ignoring the window would
// report them equal.
func TestPeriodDiffersFromCumulative(t *testing.T) {
	b := newBook(t)
	mustPost(t, b, 150, "q1 sale", dr(cash, 1000), cr(sales, 1000))
	mustPost(t, b, 160, "q1 rent", dr(rent, 400), cr(cash, 400))
	mustPost(t, b, 250, "q2 sale", dr(cash, 500), cr(sales, 500))
	mustPost(t, b, 260, "q2 rent", dr(rent, 100), cr(cash, 100))

	rows := bookChart(b)
	cum, err := statements.Derive(rows)
	if err != nil {
		t.Fatalf("statements.Derive: %v", err)
	}
	if cum.CumulativeRevenue != 1500 || cum.CumulativeExpenses != 500 || cum.CumulativeNet != 1000 {
		t.Fatalf("control moved: cumulative = %+v", cum)
	}

	es := bookEntries(b)
	q2rep, err := Derive(rows, es, q2)
	if err != nil {
		t.Fatalf("Derive(q2): %v", err)
	}
	if q2rep.PeriodRevenue != 500 || q2rep.PeriodExpenses != 100 || q2rep.PeriodNet != 400 {
		t.Fatalf("q2 = rev %d exp %d net %d, want 500/100/400",
			q2rep.PeriodRevenue, q2rep.PeriodExpenses, q2rep.PeriodNet)
	}

	// The assertion that cannot pass vacuously.
	if q2rep.PeriodRevenue == cum.CumulativeRevenue || q2rep.PeriodNet == cum.CumulativeNet {
		t.Fatalf("the period figure equals the cumulative one: %+v vs %+v", q2rep, cum)
	}

	// And Q1's figures are the other half of the same book.
	q1rep, err := Derive(rows, es, q1)
	if err != nil {
		t.Fatalf("Derive(q1): %v", err)
	}
	if q1rep.PeriodRevenue != 1000 || q1rep.PeriodExpenses != 400 || q1rep.PeriodNet != 600 {
		t.Fatalf("q1 = rev %d exp %d net %d, want 1000/400/600",
			q1rep.PeriodRevenue, q1rep.PeriodExpenses, q1rep.PeriodNet)
	}
}

// TestTilingWindowsSumToTheWhole is the end-to-end form of the closed-open
// claim: two tiling windows recover the whole range exactly. An inclusive
// Until double-counts the boundary entry and an exclusive From drops it, so
// this fails in both directions.
func TestTilingWindowsSumToTheWhole(t *testing.T) {
	if !q1.Tiles(q2) {
		t.Fatalf("precondition lost: q1 must tile q2")
	}
	es := []journal.Entry{
		entry(1, 100, dr(cash, 10), cr(sales, 10)), // exactly q1.From
		entry(2, 199, dr(rent, 3), cr(cash, 3)),    // last instant of q1
		entry(3, 200, dr(cash, 20), cr(sales, 20)), // exactly q2.From == q1.Until
		entry(4, 299, dr(wages, 5), cr(cash, 5)),   // last instant of q2
	}

	a := mustDerive(t, es, q1)
	bb := mustDerive(t, es, q2)
	w := mustDerive(t, es, whole)

	if a.Entries != 2 || bb.Entries != 2 || w.Entries != 4 {
		t.Fatalf("entry counts = %d/%d/%d, want 2/2/4", a.Entries, bb.Entries, w.Entries)
	}
	// The boundary entry belongs to exactly one window.
	if a.LastID != 2 || bb.FirstID != 3 {
		t.Fatalf("the entry at the shared boundary landed in the wrong window: q1 %+v q2 %+v", a, bb)
	}
	if a.PeriodNet+bb.PeriodNet != w.PeriodNet {
		t.Fatalf("PeriodNet %d + %d != %d", a.PeriodNet, bb.PeriodNet, w.PeriodNet)
	}
	if a.PeriodRevenue+bb.PeriodRevenue != w.PeriodRevenue {
		t.Fatalf("PeriodRevenue does not tile: %d + %d != %d", a.PeriodRevenue, bb.PeriodRevenue, w.PeriodRevenue)
	}
	if a.PeriodExpenses+bb.PeriodExpenses != w.PeriodExpenses {
		t.Fatalf("PeriodExpenses does not tile: %d + %d != %d", a.PeriodExpenses, bb.PeriodExpenses, w.PeriodExpenses)
	}
	// Per-account, both columns, over every row the whole range touched.
	for _, row := range w.Activity {
		var d, c int64
		for _, part := range []Report{a, bb} {
			if hasRow(part, row.Code) {
				got := rowOf(t, part, row.Code)
				d += got.Debits
				c += got.Credits
			}
		}
		if d != row.Debits || c != row.Credits {
			t.Fatalf("%q: tiled %d/%d, whole %d/%d", row.Code, d, c, row.Debits, row.Credits)
		}
	}
}

// TestFirstAndLastIDAreWindowScoped is the testable form of the doc claim:
// min and max over the IN-WINDOW subset, which is not the ends of the slice.
func TestFirstAndLastIDAreWindowScoped(t *testing.T) {
	es := []journal.Entry{
		entry(1, 50, dr(cash, 1), cr(sales, 1)),  // before
		entry(2, 150, dr(cash, 1), cr(sales, 1)), // in
		entry(3, 400, dr(cash, 1), cr(sales, 1)), // after
	}
	rep := mustDerive(t, es, q1)
	if rep.Entries != 1 || rep.FirstID != 2 || rep.LastID != 2 {
		t.Fatalf("FirstID/LastID = %d/%d over %d entries, want 2/2 over 1",
			rep.FirstID, rep.LastID, rep.Entries)
	}

	// Several in-window, with non-window entries on both sides.
	es = []journal.Entry{
		entry(1, 50, dr(cash, 1), cr(sales, 1)),
		entry(4, 110, dr(cash, 1), cr(sales, 1)),
		entry(7, 190, dr(cash, 1), cr(sales, 1)),
		entry(9, 400, dr(cash, 1), cr(sales, 1)),
	}
	rep = mustDerive(t, es, q1)
	if rep.Entries != 2 || rep.FirstID != 4 || rep.LastID != 7 {
		t.Fatalf("FirstID/LastID = %d/%d over %d, want 4/7 over 2",
			rep.FirstID, rep.LastID, rep.Entries)
	}
}

func TestDeriveOverAQuietWindow(t *testing.T) {
	es := []journal.Entry{entry(1, 50, dr(cash, 10), cr(sales, 10))}
	rep := mustDerive(t, es, q1)
	if rep.Entries != 0 || rep.FirstID != 0 || rep.LastID != 0 || rep.PeriodNet != 0 {
		t.Fatalf("a quiet window is a legitimate report, got %+v", rep)
	}
	if rep.Activity == nil || len(rep.Activity) != 0 {
		t.Fatalf("Activity = %v, want an empty non-nil slice", rep.Activity)
	}
	if rep.CrossWindowReversals == nil || rep.UnresolvedReversals == nil {
		t.Fatalf("the reversal slices must never be nil: %+v", rep)
	}
	if rep.Window != q1 {
		t.Fatalf("Window = %+v, want it echoed back as %+v", rep.Window, q1)
	}

	// A nil entry slice is the same report.
	nilRep := mustDerive(t, nil, q1)
	if nilRep.Entries != 0 || nilRep.Activity == nil {
		t.Fatalf("Derive(nil entries) = %+v", nilRep)
	}
}

// ----------------------------------------------- Derive: the three buckets

func TestReversalCensusCountsAnInWindowPair(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 100), cr(sales, 100)),
		reversal(2, 160, 1, dr(sales, 100), cr(cash, 100)),
	}
	rep := mustDerive(t, es, q1)
	if rep.Reversals != 1 {
		t.Fatalf("Reversals = %d, want 1", rep.Reversals)
	}
	if len(rep.CrossWindowReversals) != 0 || len(rep.UnresolvedReversals) != 0 {
		t.Fatalf("an in-window pair must land in neither other bucket: %+v", rep)
	}
	// It is a census and not a filter: the reversal's postings are in the
	// figures, which is what makes the period net zero here.
	if rep.PeriodRevenue != 0 || rep.PeriodNet != 0 {
		t.Fatalf("the reversal's postings must still be summed: %+v", rep)
	}
	if rep.Entries != 2 {
		t.Fatalf("Entries = %d, want 2", rep.Entries)
	}
}

// TestReversalCensusFlagsACrossWindowReversal is the material bucket: the
// window carries a correction to activity it never contained.
func TestReversalCensusFlagsACrossWindowReversal(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 100), cr(sales, 100)),       // in q1
		reversal(2, 250, 1, dr(sales, 100), cr(cash, 100)), // reversed in q2
	}
	rep := mustDerive(t, es, q2)
	if rep.Reversals != 0 || len(rep.UnresolvedReversals) != 0 {
		t.Fatalf("a cross-window reversal must land in neither other bucket: %+v", rep)
	}
	if len(rep.CrossWindowReversals) != 1 {
		t.Fatalf("CrossWindowReversals = %+v, want one entry", rep.CrossWindowReversals)
	}
	got := rep.CrossWindowReversals[0]
	if got.ID != 2 || got.ReversalOf != 1 || got.Total != 100 {
		t.Fatalf("CrossReversal = %+v, want {2, 1, 100}", got)
	}
	// And q1's own report sees an ordinary entry with no reversal at all.
	q1rep := mustDerive(t, es, q1)
	if q1rep.Reversals != 0 || len(q1rep.CrossWindowReversals) != 0 || len(q1rep.UnresolvedReversals) != 0 {
		t.Fatalf("q1 holds the original, not the reversal: %+v", q1rep)
	}
}

// TestReversalCensusCannotClassifyAnAbsentOriginal is the bucket that must
// not be collapsed: "could not evaluate" reported as itself. The claim is
// also that it is a function of what the CALLER passed, so the same reversal
// is classifiable when the original is in the slice and unresolved when it is
// not -- asserted here as a pair.
func TestReversalCensusCannotClassifyAnAbsentOriginal(t *testing.T) {
	rev := reversal(2, 250, 1, dr(sales, 100), cr(cash, 100))

	// Original absent: unresolved.
	rep := mustDerive(t, []journal.Entry{rev}, q2)
	if len(rep.UnresolvedReversals) != 1 || rep.UnresolvedReversals[0] != 2 {
		t.Fatalf("UnresolvedReversals = %v, want [2]", rep.UnresolvedReversals)
	}
	if rep.Reversals != 0 || len(rep.CrossWindowReversals) != 0 {
		t.Fatalf("an unresolved reversal must not be filed either way: %+v", rep)
	}

	// Same reversal, original supplied: now classifiable, and nothing is
	// unresolved. The difference is the caller's slice and nothing else.
	with := []journal.Entry{entry(1, 150, dr(cash, 100), cr(sales, 100)), rev}
	rep2 := mustDerive(t, with, q2)
	if len(rep2.UnresolvedReversals) != 0 || len(rep2.CrossWindowReversals) != 1 {
		t.Fatalf("supplying the original must move it out of unresolved: %+v", rep2)
	}

	// A reversal naming an ID beyond the slice is unresolved, not a panic:
	// indexOfID returns -1 at both ends of the search.
	far := []journal.Entry{reversal(5, 250, 9999, dr(sales, 1))}
	rep3 := mustDerive(t, far, q2)
	if len(rep3.UnresolvedReversals) != 1 || rep3.UnresolvedReversals[0] != 5 {
		t.Fatalf("a far-future ReversalOf: %v", rep3.UnresolvedReversals)
	}
	low := []journal.Entry{entry(10, 150, dr(cash, 1)), reversal(11, 250, 1, dr(sales, 1))}
	rep4 := mustDerive(t, low, q2)
	if len(rep4.UnresolvedReversals) != 1 || rep4.UnresolvedReversals[0] != 11 {
		t.Fatalf("a ReversalOf below every ID: %v", rep4.UnresolvedReversals)
	}
}

// TestAllThreeBucketsAtOnce asserts the census partitions rather than merely
// counts: three reversals, one of each kind, in one window.
func TestAllThreeBucketsAtOnce(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 10), cr(sales, 10)),       // q1, original for #4
		entry(2, 250, dr(cash, 20), cr(sales, 20)),       // q2, original for #3
		reversal(3, 260, 2, dr(sales, 20), cr(cash, 20)), // in-window pair
		reversal(4, 270, 1, dr(sales, 10), cr(cash, 10)), // cross-window
		reversal(5, 280, 77, dr(sales, 5), cr(cash, 5)),  // unresolved
	}
	rep := mustDerive(t, es, q2)
	if rep.Reversals != 1 {
		t.Fatalf("Reversals = %d, want 1", rep.Reversals)
	}
	if len(rep.CrossWindowReversals) != 1 || rep.CrossWindowReversals[0].ID != 4 {
		t.Fatalf("CrossWindowReversals = %+v, want only #4", rep.CrossWindowReversals)
	}
	if len(rep.UnresolvedReversals) != 1 || rep.UnresolvedReversals[0] != 5 {
		t.Fatalf("UnresolvedReversals = %v, want [5]", rep.UnresolvedReversals)
	}
	if rep.Entries != 4 {
		t.Fatalf("Entries = %d, want 4", rep.Entries)
	}
}

// --------------------------------------------------------- Derive: overflow

func TestDeriveOverflowInAColumn(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, maxI64)),
		entry(2, 160, dr(cash, 1)),
	}
	assertDeriveErr(t, "debit column", es, q1, ErrOverflow)

	es = []journal.Entry{
		entry(1, 150, cr(sales, maxI64)),
		entry(2, 160, cr(sales, 1)),
	}
	assertDeriveErr(t, "credit column", es, q1, ErrOverflow)

	// And exactly at the boundary it does not fire.
	ok := []journal.Entry{
		entry(1, 150, dr(cash, maxI64-1)),
		entry(2, 160, dr(cash, 1)),
	}
	rep := mustDerive(t, ok, q1)
	if rowOf(t, rep, cash).Debits != maxI64 {
		t.Fatalf("at the boundary: %+v", rep.Activity)
	}
}

// TestDeriveOverflowInPeriodNet reaches the checkedSub branch, which needs a
// NEGATIVE expense movement -- a contra expense -- beside a maximal revenue.
// Writing it as checkedAdd(rev, -exp) would wrap before the check ran.
func TestDeriveOverflowInPeriodNet(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, cr(sales, maxI64), cr(rent, 1)),
	}
	rep, err := Derive(chart(), es, q1)
	if err != ErrOverflow {
		t.Fatalf("error = %v, want ErrOverflow (rev %d, exp %d)",
			err, rep.PeriodRevenue, rep.PeriodExpenses)
	}

	// One below the boundary computes, and the figures prove the branch was
	// the one under test: a negative PeriodExpenses.
	ok := []journal.Entry{entry(1, 150, cr(sales, maxI64-1), cr(rent, 1))}
	good := mustDerive(t, ok, q1)
	if good.PeriodExpenses != -1 {
		t.Fatalf("PeriodExpenses = %d, want -1 (a contra expense)", good.PeriodExpenses)
	}
	if good.PeriodNet != maxI64 {
		t.Fatalf("PeriodNet = %d, want maxI64", good.PeriodNet)
	}
}

// ------------------------------------------------------ purity and freshness

func TestDeriveIsPure(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 1000), cr(sales, 1000)),
		reversal(2, 160, 1, dr(sales, 1000), cr(cash, 1000)),
		entry(3, 250, dr(rent, 7), cr(cash, 7)),
	}
	rows := chart()

	a, err := Derive(rows, es, whole)
	if err != nil {
		t.Fatalf("first: %v", err)
	}
	b, err := Derive(rows, es, whole)
	if err != nil {
		t.Fatalf("second: %v", err)
	}
	if a.Entries != b.Entries || a.PeriodNet != b.PeriodNet || len(a.Activity) != len(b.Activity) {
		t.Fatalf("not deterministic: %+v vs %+v", a, b)
	}
	for i := range a.Activity {
		if a.Activity[i] != b.Activity[i] {
			t.Fatalf("Activity[%d]: %+v vs %+v", i, a.Activity[i], b.Activity[i])
		}
	}

	// The inputs are untouched, including each entry's Postings slice.
	if len(rows) != 8 || rows[0].Code != cash || rows[0].Debits != 0 {
		t.Fatalf("Derive mutated the chart: %+v", rows)
	}
	if len(es) != 3 || es[0].ID != 1 || len(es[0].Postings) != 2 ||
		es[0].Postings[0] != dr(cash, 1000) {
		t.Fatalf("Derive mutated the entries: %+v", es)
	}

	// The returned slices are fresh per call, so a caller may keep and
	// mutate one without reaching the other.
	a.Activity[0].Debits = 42
	a.UnresolvedReversals = append(a.UnresolvedReversals, 99)
	if b.Activity[0].Debits == 42 || len(b.UnresolvedReversals) != 0 {
		t.Fatalf("two calls share backing storage: %+v", b)
	}
}

func TestMustDerive(t *testing.T) {
	es := []journal.Entry{entry(1, 150, dr(cash, 10), cr(sales, 10))}
	rep := MustDerive(chart(), es, q1)
	if rep.Entries != 1 || rep.PeriodRevenue != 10 {
		t.Fatalf("MustDerive = %+v", rep)
	}
	mustPanicWith(t, ErrInvalidWindow.Error(), func() {
		MustDerive(chart(), es, Window{From: 5, Until: 5})
	})
	mustPanicWith(t, ErrUnknownAccount.Error(), func() {
		MustDerive(chart(), []journal.Entry{entry(1, 150, dr("9999", 1))}, q1)
	})
}

// ------------------------------------------------------- Activity, ActivityIn

// TestMovementIsJournalsDefinition pins Movement to journal.Account.Balance
// for all five kinds and in both directions, which is the point of reaching
// through journal rather than re-deriving the normal-balance rule.
func TestMovementIsJournalsDefinition(t *testing.T) {
	kinds := []journal.Kind{
		journal.Asset, journal.Liability, journal.Equity,
		journal.Revenue, journal.Expense,
	}
	for _, k := range kinds {
		for _, pair := range [][2]int64{{10, 4}, {4, 10}, {0, 0}, {7, 7}} {
			a := Activity{Kind: k, Debits: pair[0], Credits: pair[1]}
			want := journal.Account{Kind: k, Debits: pair[0], Credits: pair[1]}.Balance()
			if got := a.Movement(); got != want {
				t.Fatalf("Kind %v, %d/%d: Movement = %d, journal says %d",
					k, pair[0], pair[1], got, want)
			}
			if got := a.RawDelta(); got != pair[0]-pair[1] {
				t.Fatalf("RawDelta = %d, want %d", got, pair[0]-pair[1])
			}
		}
	}
	// The directions that make it a real assertion rather than a tautology.
	if (Activity{Kind: journal.Revenue, Credits: 10}).Movement() != 10 {
		t.Fatalf("a revenue credit must read positive")
	}
	if (Activity{Kind: journal.Revenue, Debits: 10}).Movement() != -10 {
		t.Fatalf("a contra revenue must read negative")
	}
	if (Activity{Kind: journal.Expense, Debits: 10}).Movement() != 10 {
		t.Fatalf("an expense debit must read positive")
	}
}

// TestRawDeltaSumsToZeroOverBalancedEntries is the consistency check RawDelta
// exists for, and it holds over the whole report precisely because Derive
// never drops an in-window posting.
func TestRawDeltaSumsToZeroOverBalancedEntries(t *testing.T) {
	b := newBook(t)
	mustPost(t, b, 150, "sale", dr(cash, 1000), cr(sales, 1000))
	mustPost(t, b, 160, "rent", dr(rent, 400), cr(cash, 400))
	mustPost(t, b, 170, "accrue", dr(wages, 250), cr(payable, 250))
	mustPost(t, b, 180, "invoice", dr(ar, 90), cr(sales, 90))

	rep, err := Derive(bookChart(b), bookEntries(b), q1)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	var sum int64
	for _, a := range rep.Activity {
		sum += a.RawDelta()
	}
	if sum != 0 {
		t.Fatalf("sum of RawDelta = %d over %+v, want 0", sum, rep.Activity)
	}
	if len(rep.Activity) != 6 {
		t.Fatalf("Activity = %+v, want six touched accounts", rep.Activity)
	}
}

func TestActivityInCountsPerSection(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 1000), cr(sales, 1000)),
		entry(2, 160, dr(ar, 90), cr(sales, 90)),
		entry(3, 170, dr(wages, 250), cr(payable, 250)),
		entry(4, 180, dr(rent, 400), cr(cash, 400)),
		entry(5, 190, dr(cash, 5), cr(capital, 5)),
	}
	rep := mustDerive(t, es, q1)

	cases := []struct {
		sec  statements.Section
		want int
	}{
		{statements.SectionAssets, 2},      // cash, ar
		{statements.SectionClaims, 2},      // payable, capital
		{statements.SectionPerformance, 3}, // sales, rent, wages
	}
	total := 0
	for _, c := range cases {
		if got := rep.ActivityIn(c.sec); got != c.want {
			t.Fatalf("ActivityIn(%v) = %d, want %d over %+v", c.sec, got, c.want, rep.Activity)
		}
		total += c.want
	}
	// The partition is total over what Derive can emit, so the three
	// sections account for every row and no row is counted twice.
	if total != len(rep.Activity) {
		t.Fatalf("the sections cover %d of %d rows", total, len(rep.Activity))
	}

	// A hand-built row with an invalid Kind is counted in no section -- the
	// same posture as statements' own census, and Derive cannot produce it.
	bad := Report{Activity: []Activity{{Code: "x", Kind: journal.Kind(9)}}}
	for _, c := range cases {
		if got := bad.ActivityIn(c.sec); got != 0 {
			t.Fatalf("an invalid Kind was counted in %v", c.sec)
		}
	}
	if got := rep.ActivityIn(statements.Section(0)); got != 0 {
		t.Fatalf("Section(0) counted %d rows", got)
	}
}

// ---------------------------------------------------------- ClosingEntry

func sum(t *testing.T, ps []journal.Posting) (debits, credits int64) {
	t.Helper()
	for _, p := range ps {
		if !p.Side.Valid() || p.Amount <= 0 {
			t.Fatalf("ClosingEntry emitted an unpostable posting: %+v", p)
		}
		if p.Side == journal.Debit {
			debits += p.Amount
		} else {
			credits += p.Amount
		}
	}
	return debits, credits
}

// assertPostable asserts the two properties ClosingEntry's doc claims hold of
// every non-error return: the postings balance, and both sides are present.
// journal refuses a one-sided entry, so the second is not implied by the
// first when the slice is empty on one side.
func assertPostable(t *testing.T, label string, ps []journal.Posting) {
	t.Helper()
	if len(ps) < 2 {
		t.Fatalf("%s: %d postings, journal needs at least two", label, len(ps))
	}
	d, c := sum(t, ps)
	if d != c {
		t.Fatalf("%s: debits %d != credits %d over %+v", label, d, c, ps)
	}
	if d == 0 {
		t.Fatalf("%s: both sides are zero", label)
	}
}

func TestClosingEntrySweepsAProfitToEquity(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 1000), cr(sales, 1000)),
		entry(2, 160, dr(rent, 400), cr(cash, 400)),
	}
	rep := mustDerive(t, es, q1)

	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry: %v", err)
	}
	assertPostable(t, "profit", ps)
	if len(ps) != 3 {
		t.Fatalf("postings = %+v, want sales, rent and equity", ps)
	}
	// Revenue moved normally (credit), so it closes with a DEBIT; expense
	// moved normally (debit), so it closes with a CREDIT; the net profit is
	// CREDITED to equity, equity being credit-normal.
	want := []journal.Posting{
		dr(sales, 1000),
		cr(rent, 400),
		cr(retained, 600),
	}
	for i, w := range want {
		if ps[i] != w {
			t.Fatalf("postings[%d] = %+v, want %+v", i, ps[i], w)
		}
	}
	// No balance-sheet account is touched: this closes nominal accounts only.
	for _, p := range ps {
		if p.Account == cash || p.Account == ar || p.Account == payable {
			t.Fatalf("the sweep touched a balance-sheet account: %+v", p)
		}
	}
}

func TestClosingEntrySweepsALossToEquity(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 400), cr(sales, 400)),
		entry(2, 160, dr(rent, 1000), cr(cash, 1000)),
	}
	rep := mustDerive(t, es, q1)
	if rep.PeriodNet != -600 {
		t.Fatalf("precondition lost: PeriodNet = %d, want -600", rep.PeriodNet)
	}
	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry: %v", err)
	}
	assertPostable(t, "loss", ps)
	if ps[2] != dr(retained, 600) {
		t.Fatalf("equity posting = %+v, want a 600 DEBIT (a loss)", ps[2])
	}
}

// TestClosingEntryHandlesAContraNominalAccount is the case the four-way side
// rule exists for: a nominal account that moved AGAINST its normal direction
// closes on its normal side, not its opposite.
func TestClosingEntryHandlesAContraNominalAccount(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(sales, 100), cr(cash, 100)), // a contra revenue
		entry(2, 160, cr(rent, 50), dr(cash, 50)),    // a contra expense
	}
	rep := mustDerive(t, es, q1)
	if rep.PeriodRevenue != -100 || rep.PeriodExpenses != -50 || rep.PeriodNet != -50 {
		t.Fatalf("precondition lost: %+v", rep)
	}
	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry: %v", err)
	}
	assertPostable(t, "contra", ps)
	// Revenue moved contra (debit), so it closes with a CREDIT; expense
	// moved contra (credit), so it closes with a DEBIT.
	if ps[0] != cr(sales, 100) {
		t.Fatalf("contra revenue closes as %+v, want a 100 CREDIT", ps[0])
	}
	if ps[1] != dr(rent, 50) {
		t.Fatalf("contra expense closes as %+v, want a 50 DEBIT", ps[1])
	}
	if ps[2] != dr(retained, 50) {
		t.Fatalf("equity = %+v, want a 50 DEBIT", ps[2])
	}
}

// TestClosingEntryWhenRevenueExactlyOffsetsExpense proves the equity posting
// is OMITTED rather than emitted as a zero, and that what remains still
// balances and still carries both sides.
func TestClosingEntryWhenRevenueExactlyOffsetsExpense(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 500), cr(sales, 500)),
		entry(2, 160, dr(rent, 500), cr(cash, 500)),
	}
	rep := mustDerive(t, es, q1)
	if rep.PeriodNet != 0 {
		t.Fatalf("precondition lost: PeriodNet = %d", rep.PeriodNet)
	}
	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry: %v", err)
	}
	if len(ps) != 2 {
		t.Fatalf("postings = %+v, want no equity posting at all", ps)
	}
	for _, p := range ps {
		if p.Account == retained {
			t.Fatalf("a zero net must emit no equity posting, got %+v", p)
		}
	}
	assertPostable(t, "zero net", ps)
}

func TestClosingEntryNothingToClose(t *testing.T) {
	// A window with movement, all of it on the balance sheet.
	es := []journal.Entry{entry(1, 150, dr(cash, 100), cr(payable, 100))}
	rep := mustDerive(t, es, q1)
	if len(rep.Activity) != 2 {
		t.Fatalf("precondition lost: %+v", rep.Activity)
	}
	if _, err := rep.ClosingEntry(retained); err != ErrNothingToClose {
		t.Fatalf("error = %v, want ErrNothingToClose", err)
	}

	// And a quiet window likewise, rather than an empty slice journal would
	// refuse one call later.
	quiet := mustDerive(t, nil, q1)
	ps, err := quiet.ClosingEntry(retained)
	if err != ErrNothingToClose {
		t.Fatalf("quiet window: error = %v, want ErrNothingToClose", err)
	}
	if ps != nil {
		t.Fatalf("quiet window: postings = %+v, want nil", ps)
	}

	// A nominal account that moved equally both ways has zero movement and
	// is skipped, which is also ErrNothingToClose rather than a zero posting.
	wash := mustDerive(t, []journal.Entry{
		entry(1, 150, dr(sales, 10), cr(cash, 10)),
		entry(2, 160, cr(sales, 10), dr(cash, 10)),
	}, q1)
	if !hasRow(wash, sales) {
		t.Fatalf("precondition lost: sales must be a row with zero movement")
	}
	if rowOf(t, wash, sales).Movement() != 0 {
		t.Fatalf("precondition lost: sales movement = %d", rowOf(t, wash, sales).Movement())
	}
	if _, err := wash.ClosingEntry(retained); err != ErrNothingToClose {
		t.Fatalf("a washed nominal account: error = %v, want ErrNothingToClose", err)
	}
}

func TestClosingEntryRejectsABadEquityCode(t *testing.T) {
	es := []journal.Entry{
		entry(1, 150, dr(cash, 1000), cr(sales, 1000)),
		entry(2, 160, dr(rent, 400), cr(cash, 400)),
	}
	rep := mustDerive(t, es, q1)

	if _, err := rep.ClosingEntry(""); err != ErrInvalidEquityCode {
		t.Fatalf("empty: error = %v, want ErrInvalidEquityCode", err)
	}
	long := ""
	for i := 0; i < journal.MaxCodeLen+1; i++ {
		long += "x"
	}
	if _, err := rep.ClosingEntry(long); err != ErrInvalidEquityCode {
		t.Fatalf("over-long: error = %v, want ErrInvalidEquityCode", err)
	}
	// Exactly at the cap is accepted, so the boundary is not off by one.
	atCap := long[:journal.MaxCodeLen]
	if _, err := rep.ClosingEntry(atCap); err != nil {
		t.Fatalf("a code exactly at MaxCodeLen: %v", err)
	}

	// A nominal code being swept: the entry would balance and mean nothing.
	for _, code := range []string{sales, rent} {
		if _, err := rep.ClosingEntry(code); err != ErrEquityCodeIsNominal {
			t.Fatalf("equityCode %q: error = %v, want ErrEquityCodeIsNominal", code, err)
		}
	}
	// A balance-sheet code is NOT refused -- Report does not retain the
	// chart, so this is the documented limit rather than an oversight, and
	// asserting it is how the limit stays honest.
	for _, code := range []string{payable, cash} {
		ps, err := rep.ClosingEntry(code)
		if err != nil {
			t.Fatalf("equityCode %q: %v -- the doc says this CANNOT be caught", code, err)
		}
		assertPostable(t, "wrong-kind equity code", ps)
	}
}

func TestClosingEntryRejectsAnInvalidKindInAHandBuiltReport(t *testing.T) {
	rep := Report{Activity: []Activity{{Code: "x", Kind: journal.Kind(9), Credits: 1}}}
	if _, err := rep.ClosingEntry(retained); err != ErrInvalidKind {
		t.Fatalf("error = %v, want ErrInvalidKind", err)
	}
}

// TestClosingEntryNominalAccountBoundary is the 63-vs-64 boundary: the equity
// posting is the 64th, so 63 nominal accounts fit and 64 do not.
func TestClosingEntryNominalAccountBoundary(t *testing.T) {
	build := func(n int) Report {
		rows := []Activity{}
		for i := 0; i < n; i++ {
			rows = append(rows, Activity{Code: nominalCode(i), Kind: journal.Revenue, Credits: 1})
		}
		return Report{Activity: rows}
	}

	fits := journal.MaxPostingsPerEntry - 1 // 63: the equity posting is the 64th
	ps, err := build(fits).ClosingEntry(retained)
	if err != nil {
		t.Fatalf("%d nominal accounts: %v", fits, err)
	}
	if len(ps) != journal.MaxPostingsPerEntry {
		t.Fatalf("%d accounts gave %d postings, want %d", fits, len(ps), journal.MaxPostingsPerEntry)
	}
	assertPostable(t, "at the cap", ps)

	if _, err := build(fits + 1).ClosingEntry(retained); err != ErrTooManyNominalAccounts {
		t.Fatalf("%d nominal accounts: error = %v, want ErrTooManyNominalAccounts", fits+1, err)
	}

	// With a zero net there is no equity posting, so a full 64 nominal
	// accounts fit -- the boundary is on the POSTING count, not on the
	// account count, and this is the case that tells the two apart.
	rows := []Activity{}
	for i := 0; i < journal.MaxPostingsPerEntry; i++ {
		a := Activity{Code: nominalCode(i), Kind: journal.Revenue, Credits: 1}
		if i%2 == 1 {
			a = Activity{Code: nominalCode(i), Kind: journal.Expense, Debits: 1}
		}
		rows = append(rows, a)
	}
	even, err := Report{Activity: rows}.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("64 nominal accounts with a zero net: %v", err)
	}
	if len(even) != journal.MaxPostingsPerEntry {
		t.Fatalf("got %d postings, want %d", len(even), journal.MaxPostingsPerEntry)
	}
	assertPostable(t, "64 with no equity posting", even)
}

// nominalCode builds distinct ascending codes in the 9xx band, clear of every
// code in chart(). It slices a string rather than converting a byte, which is
// the conversion go vet objects to.
func nominalCode(i int) string {
	const d = "0123456789"
	return "9" + d[i/10:i/10+1] + d[i%10:i%10+1]
}

// TestClosingEntryOverflowNeedsAHandBuiltReport records both halves: the
// overflow branch is real, and it is UNREACHABLE through Derive, because
// Derive's postings carry positive amounts and its columns are sums of them.
// TestClosingEntryRejectsNegativeColumns covers ErrNegativeColumns, which an
// adversarial audit of this package demanded: it produced a hand-built Report
// that ClosingEntry turned into a balanced, postable, SIGN-INVERTED entry with
// err == nil.
//
// The refusal is the cheap half. The expensive half is the FIRST block, which
// reproduces the audit's input and asserts the WRAP is real -- without it this
// test proves only that the guard fires on some input, not that the input
// mattered, and a reader cannot tell a load-bearing guard from a defensive
// one. statements.ErrNegativeTotals is the precedent and the same argument
// applies here: journal.Account.Balance subtracts unchecked, so a wrapped
// figure arrives before any guard in this package runs.
func TestClosingEntryRejectsNegativeColumns(t *testing.T) {
	// The audit's exact input. Revenue is credit-normal, so Movement is
	// Credits-Debits = maxI64-(-2), which wraps to minI64+1.
	audit := Activity{Code: sales, Kind: journal.Revenue, Debits: -2, Credits: maxI64}

	m := audit.Movement()
	if m >= 0 {
		t.Fatalf("the wrap this test exists for did not happen: Movement = %d", m)
	}
	if m != minI64+1 {
		t.Fatalf("Movement = %d, want minI64+1 (%d)", m, minI64+1)
	}
	// And the wrap defeats every downstream guard, which is why the check has
	// to be at the boundary: it is nonzero so the m == 0 skip does not fire,
	// and it is not minI64 so magnitude reports success.
	if m == 0 {
		t.Fatalf("precondition lost: a zero movement is skipped, not swept")
	}
	if amt, ok := magnitude(m); !ok {
		t.Fatalf("precondition lost: magnitude refused %d, so ErrOverflow would have caught this", m)
	} else if amt != maxI64 {
		t.Fatalf("magnitude(%d) = %d, want maxI64", m, amt)
	}
	// Now the inversion itself. The honest row is the same account with the
	// same Credits and the negative Debits replaced by zero, and it is swept
	// through the SHIPPING function rather than by re-deriving the side rule
	// here -- a test holding its own copy of the code under test is not a test
	// of it.
	honest := Report{Activity: []Activity{{Code: sales, Kind: journal.Revenue, Credits: maxI64}}}
	hps, err := honest.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("the honest row did not sweep: %v", err)
	}
	if hps[0].Account != sales || hps[0].Side != journal.Debit {
		t.Fatalf("honest sweep of an EARNED revenue account = %+v, want a Debit on %s", hps[0], sales)
	}
	// The side rule's only input is the SIGN of Movement. The honest row's is
	// positive and the wrapped row's is negative, so the same rule, fed the
	// wrapped number, must answer Credit where it answered Debit: a
	// sign-inverted entry that still balances and that journal accepts.
	if hm := honest.Activity[0].Movement(); hm <= 0 || m >= 0 {
		t.Fatalf("the sign inversion is gone: honest %d, wrapped %d", hm, m)
	}

	rep := Report{Activity: []Activity{audit}}
	if _, err := rep.ClosingEntry(retained); err != ErrNegativeColumns {
		t.Fatalf("error = %v, want ErrNegativeColumns", err)
	}

	// Both columns, separately: one check covering a disjunction can pass with
	// half of it missing.
	cases := []struct {
		label string
		row   Activity
	}{
		{"negative Debits", Activity{Code: sales, Kind: journal.Revenue, Debits: -1, Credits: 10}},
		{"negative Credits", Activity{Code: rent, Kind: journal.Expense, Debits: 10, Credits: -1}},
		// Before the partition, not after it: an Asset row is skipped by the
		// nominal filter, so a guard placed after the filter would let this
		// one through and the stated guarantee would be false.
		{"negative column on a NON-nominal row", Activity{Code: cash, Kind: journal.Asset, Debits: -1}},
		// An invalid Kind reaches SectionOf, which is checked after this
		// guard, so the column answer must win: a Report can be wrong two ways
		// at once and the error must name the one that is checked first.
		{"negative column and an invalid Kind", Activity{Code: cash, Kind: journal.Kind(0), Credits: -1}},
	}
	for _, c := range cases {
		one := Report{Activity: []Activity{c.row}}
		if _, err := one.ClosingEntry(retained); err != ErrNegativeColumns {
			t.Fatalf("%s: error = %v, want ErrNegativeColumns", c.label, err)
		}
	}

	// A bad row AFTER good ones is still refused outright, with nothing
	// emitted -- the loop must not return a partial sweep of the rows it got
	// through before the bad one.
	trailing := Report{Activity: []Activity{
		{Code: sales, Kind: journal.Revenue, Credits: 1000},
		{Code: rent, Kind: journal.Expense, Debits: 400},
		{Code: wages, Kind: journal.Expense, Debits: -1},
	}}
	ps, err := trailing.ClosingEntry(retained)
	if err != ErrNegativeColumns {
		t.Fatalf("trailing bad row: error = %v, want ErrNegativeColumns", err)
	}
	if ps != nil {
		t.Fatalf("trailing bad row: returned %d posting(s), want nil", len(ps))
	}

	// The boundary: zero is not negative. A guard written <= 0 would refuse
	// every single-column account, which is most of them.
	zero := Report{Activity: []Activity{
		{Code: sales, Kind: journal.Revenue, Debits: 0, Credits: 500},
		{Code: rent, Kind: journal.Expense, Debits: 500, Credits: 0},
	}}
	ok, err := zero.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("zero columns are not negative: %v", err)
	}
	assertPostable(t, "zero columns", ok)
}

func TestClosingEntryOverflowNeedsAHandBuiltReport(t *testing.T) {
	// magnitude's minInt64 branch, reached through the NET accumulator, which
	// is the only door left now that ErrNegativeColumns closes the per-row
	// one. Two expense rows of movement 1 and maxI64: net runs 0, -1, then
	// -1-maxI64 = minInt64, which checkedSub accepts because minInt64 is a
	// representable result and not an overflow. magnitude is what refuses it.
	rep := Report{Activity: []Activity{
		{Code: nominalCode(5), Kind: journal.Expense, Debits: 1},
		{Code: nominalCode(6), Kind: journal.Expense, Debits: maxI64},
	}}
	// Non-vacuity: both columns are non-negative, so this input is NOT being
	// refused by the negative-column guard, and each row's movement is an
	// ordinary positive number. The minInt64 is manufactured by the
	// accumulation, not supplied.
	for i, a := range rep.Activity {
		if a.Debits < 0 || a.Credits < 0 {
			t.Fatalf("row %d is not the case this test names: %+v", i, a)
		}
	}
	if m := rep.Activity[1].Movement(); m != maxI64 {
		t.Fatalf("precondition lost: row 1 Movement = %d, want maxI64", m)
	}
	if _, err := rep.ClosingEntry(retained); err != ErrOverflow {
		t.Fatalf("error = %v, want ErrOverflow", err)
	}

	// The net accumulator's own overflow: two maximal revenue accounts.
	two := Report{Activity: []Activity{
		{Code: nominalCode(1), Kind: journal.Revenue, Credits: maxI64},
		{Code: nominalCode(2), Kind: journal.Revenue, Credits: maxI64},
	}}
	if _, err := two.ClosingEntry(retained); err != ErrOverflow {
		t.Fatalf("net accumulator: error = %v, want ErrOverflow", err)
	}

	// checkedSub's branch, via an expense whose movement is maximal.
	sub := Report{Activity: []Activity{
		{Code: nominalCode(3), Kind: journal.Revenue, Debits: maxI64},
		{Code: nominalCode(4), Kind: journal.Expense, Debits: maxI64},
	}}
	if _, err := sub.ClosingEntry(retained); err != ErrOverflow {
		t.Fatalf("net subtraction: error = %v, want ErrOverflow", err)
	}

	// And one below the boundary computes, so the guard is not simply
	// refusing large numbers.
	ok := Report{Activity: []Activity{
		{Code: sales, Kind: journal.Revenue, Credits: maxI64},
	}}
	ps, err := ok.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("a single maximal revenue account: %v", err)
	}
	assertPostable(t, "maximal revenue", ps)
}

// ------------------------------------------------------- the end-to-end case

// TestClosingEntryIsAcceptedByTheBookItCameFrom is the strongest test here:
// it builds a real journal.Book, derives a period over its own entries, and
// POSTS the returned closing entry back. journal validates balance, codes,
// posting count and the backdating seal on the way in, so acceptance is an
// assertion about all of them at once -- and the nominal balances afterwards
// are the assertion that the sweep did what it says.
func TestClosingEntryIsAcceptedByTheBookItCameFrom(t *testing.T) {
	b := newBook(t)
	mustPost(t, b, 150, "sale", dr(cash, 1000), cr(sales, 1000))
	mustPost(t, b, 160, "rent", dr(rent, 400), cr(cash, 400))
	mustPost(t, b, 170, "wages", dr(wages, 250), cr(cash, 250))

	rep, err := Derive(bookChart(b), bookEntries(b), q1)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	if rep.PeriodNet != 350 {
		t.Fatalf("PeriodNet = %d, want 350", rep.PeriodNet)
	}

	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry: %v", err)
	}
	assertPostable(t, "end to end", ps)

	id, err := b.Post(199, "close q1", ps)
	if err != nil {
		t.Fatalf("the book refused its own closing entry: %v", err)
	}
	if id == 0 {
		t.Fatalf("Post returned id 0")
	}
	if !b.IsBalanced() {
		t.Fatalf("the book is unbalanced after the close")
	}

	// Every nominal account is now flat, and the net is in equity. Over a
	// window covering the whole book, period movement IS cumulative balance,
	// which is what makes this assertion available here and is exactly the
	// condition ClosingEntry's doc warns a caller not to assume in general.
	for _, code := range []string{sales, rent, wages} {
		bal, ok := b.Balance(code)
		if !ok {
			t.Fatalf("Balance(%q): not found", code)
		}
		if bal != 0 {
			t.Fatalf("Balance(%q) = %d after the close, want 0", code, bal)
		}
	}
	bal, ok := b.Balance(retained)
	if !ok || bal != 350 {
		t.Fatalf("Balance(%q) = %d (ok %v), want 350", retained, bal, ok)
	}

	// The income statement over the closed book now reads zero, which is the
	// statements-level evidence that the sweep landed.
	after, err := statements.Derive(bookChart(b))
	if err != nil {
		t.Fatalf("statements.Derive: %v", err)
	}
	if after.CumulativeNet != 0 {
		t.Fatalf("CumulativeNet = %d after the close, want 0", after.CumulativeNet)
	}
	if after.Equity != 350 {
		t.Fatalf("Equity = %d, want 350", after.Equity)
	}
}

// TestReportingASealedWindowStillWorks records the read/write asymmetry:
// journal.Close refuses WRITES at or before its cutoff and says nothing about
// reads, so a sealed period remains reportable and the closing entry comes
// back as journal's own ErrPeriodClosed rather than being pre-empted here.
func TestReportingASealedWindowStillWorks(t *testing.T) {
	b := newBook(t)
	mustPost(t, b, 150, "sale", dr(cash, 1000), cr(sales, 1000))
	if err := b.Close(199); err != nil {
		t.Fatalf("Close: %v", err)
	}

	rep, err := Derive(bookChart(b), bookEntries(b), q1)
	if err != nil {
		t.Fatalf("a sealed window must still be REPORTABLE: %v", err)
	}
	if rep.PeriodRevenue != 1000 {
		t.Fatalf("PeriodRevenue = %d, want 1000", rep.PeriodRevenue)
	}

	ps, err := rep.ClosingEntry(retained)
	if err != nil {
		t.Fatalf("ClosingEntry must not pre-empt the seal: %v", err)
	}
	if _, err := b.Post(199, "close", ps); err == nil {
		t.Fatalf("the book accepted a write into a sealed period")
	}
	// Dated after the seal it is accepted, which is what makes the refusal
	// above about the seal rather than about the postings.
	if _, err := b.Post(250, "close", ps); err != nil {
		t.Fatalf("the same postings dated after the seal: %v", err)
	}
}

// TestJournalsOwnOrderingMeetsThePreconditions is the test for the choice
// recorded in DISCOVERY.md § 4: both ordering preconditions are ones journal
// GUARANTEES, and the At ordering is deliberately not one of them. It posts
// entries in DESCENDING At order -- legal backdating -- and asserts Derive
// accepts the book's own enumeration anyway.
func TestJournalsOwnOrderingMeetsThePreconditions(t *testing.T) {
	b := newBook(t)
	mustPost(t, b, 190, "late", dr(cash, 3), cr(sales, 3))
	mustPost(t, b, 150, "backdated", dr(cash, 2), cr(sales, 2))
	mustPost(t, b, 110, "backdated further", dr(cash, 1), cr(sales, 1))

	es := bookEntries(b)
	// IDs ascend with posting order, so At descends across them.
	if len(es) != 3 || es[0].At <= es[2].At {
		t.Fatalf("precondition lost: At must descend over %+v", es)
	}
	rows := bookChart(b)
	prev := ""
	for _, a := range rows {
		if a.Code <= prev {
			t.Fatalf("IterateAccounts is documented as ascending, got %+v", rows)
		}
		prev = a.Code
	}

	rep, err := Derive(rows, es, q1)
	if err != nil {
		t.Fatalf("Derive over a backdated book: %v", err)
	}
	if rep.Entries != 3 || rep.FirstID != 1 || rep.LastID != 3 || rep.PeriodRevenue != 6 {
		t.Fatalf("report = %+v", rep)
	}

	// Entries(from, limit) is the other documented producer; it must meet
	// the same precondition.
	paged := b.Entries(1, 10)
	if _, err := Derive(rows, paged, q1); err != nil {
		t.Fatalf("Derive over Book.Entries: %v", err)
	}
}

// TestMaxAccountsIsStatementsMaxRows records that the cap is REACHED THROUGH
// statements rather than restated, so a change there cannot leave two numbers
// disagreeing. It is a one-line test for a one-line claim, and it is the kind
// of claim that otherwise rots.
func TestMaxAccountsIsStatementsMaxRows(t *testing.T) {
	if MaxAccounts != statements.MaxRows {
		t.Fatalf("MaxAccounts = %d, statements.MaxRows = %d", MaxAccounts, statements.MaxRows)
	}
	if MaxAccounts != journal.MaxAccountsLimit {
		t.Fatalf("MaxAccounts = %d, journal.MaxAccountsLimit = %d", MaxAccounts, journal.MaxAccountsLimit)
	}
	// MaxEntries is this package's own decision and is deliberately far
	// below journal's, for the cost reason the doc states.
	if MaxEntries >= journal.MaxEntriesLimit {
		t.Fatalf("MaxEntries = %d must be far below journal's %d", MaxEntries, journal.MaxEntriesLimit)
	}
}
