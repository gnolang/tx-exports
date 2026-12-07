package statements

import (
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
)

// Two disciplines run through this file and both are specific to what this
// package claims.
//
// First, the balance-sheet identity is a CONSTANT TRUE over any chart drawn
// from a journal.Book (package doc, DISCOVERY.md § 4), so a test that builds a
// book, derives, and asserts Assets == Claims is asserting nothing — it passes
// under an implementation that classifies every account at random. Every test
// here that touches the identity asserts either the DERIVATION
// (Assets - Claims == sum of RawDelta, which holds over arbitrary rows and is
// the whole proof) or the VACUITY (the same equality surviving a chart miscoded
// on purpose). Neither form can be satisfied by accident.
//
// Second, the census is sound-but-incomplete and the incompleteness is a
// published claim, so it is asserted as a behaviour rather than described:
// TestCensusCannotCatchSameSideMisclassification exists to fail if the package
// ever starts catching a case the docs say it cannot, which would mean the
// docs are wrong rather than the package improved.

const maxI64 int64 = 9223372036854775807

// minI64 is not -maxI64 and that asymmetry is the whole point of one case
// below: negating it wraps it back to itself, so a checkedSub written as
// checkedAdd(a, -b) loses the overflow before it can be detected.
const minI64 int64 = -9223372036854775808

const (
	cash     = "1000"
	ar       = "1100"
	payable  = "2000"
	capital  = "3000"
	sales    = "4000"
	rent     = "5000"
	miscoded = "1200" // a payables account under r/books' asset code range
)

// --- fixtures -------------------------------------------------------------

// newBook is the reference chart: six accounts covering all five kinds, four
// entries, every figure hand-computed in TestDeriveFiguresOverABookChart.
func newBook(t *testing.T) *journal.Book {
	t.Helper()
	b := journal.MustNew(32, 1000)
	b.MustOpen(cash, "Cash", journal.Asset)
	b.MustOpen(ar, "Accounts receivable", journal.Asset)
	b.MustOpen(payable, "Accounts payable", journal.Liability)
	b.MustOpen(capital, "Owner capital", journal.Equity)
	b.MustOpen(sales, "Sales", journal.Revenue)
	b.MustOpen(rent, "Rent expense", journal.Expense)
	post(t, b, 1, cash, capital, 10000) // owner contribution
	post(t, b, 2, ar, sales, 4000)      // sale on credit
	post(t, b, 3, cash, ar, 1500)       // collection
	post(t, b, 4, rent, payable, 700)   // rent accrued
	return b
}

// crossSideBook is newBook with the payables account coded and classified as
// an asset: the r/books failure mode exactly, where kindFromCode reads the
// code's first digit and the account NAME is free text nothing checks. The
// book is balanced, internally consistent, and misstated.
func crossSideBook(t *testing.T) *journal.Book {
	t.Helper()
	b := journal.MustNew(32, 1000)
	b.MustOpen(cash, "Cash", journal.Asset)
	b.MustOpen(ar, "Accounts receivable", journal.Asset)
	b.MustOpen(miscoded, "Accounts payable", journal.Asset) // <-- the defect
	b.MustOpen(capital, "Owner capital", journal.Equity)
	b.MustOpen(sales, "Sales", journal.Revenue)
	b.MustOpen(rent, "Rent expense", journal.Expense)
	post(t, b, 1, cash, capital, 10000)
	post(t, b, 2, ar, sales, 4000)
	post(t, b, 3, cash, ar, 1500)
	post(t, b, 4, rent, miscoded, 700)
	return b
}

// sameSideBook is newBook with owner capital classified as a liability. Both
// kinds are credit-normal, so no balance goes negative and the census is
// blind to it. This is the shape journal's obligation 7 names.
func sameSideBook(t *testing.T) *journal.Book {
	t.Helper()
	b := journal.MustNew(32, 1000)
	b.MustOpen(cash, "Cash", journal.Asset)
	b.MustOpen(ar, "Accounts receivable", journal.Asset)
	b.MustOpen(payable, "Accounts payable", journal.Liability)
	b.MustOpen(capital, "Owner capital", journal.Liability) // <-- the defect
	b.MustOpen(sales, "Sales", journal.Revenue)
	b.MustOpen(rent, "Rent expense", journal.Expense)
	post(t, b, 1, cash, capital, 10000)
	post(t, b, 2, ar, sales, 4000)
	post(t, b, 3, cash, ar, 1500)
	post(t, b, 4, rent, payable, 700)
	return b
}

func post(t *testing.T, b *journal.Book, at int64, dr, cr string, amount int64) {
	t.Helper()
	b.MustPost(at, "", []journal.Posting{
		{Account: dr, Side: journal.Debit, Amount: amount},
		{Account: cr, Side: journal.Credit, Amount: amount},
	})
}

// rowsOf is how every consumer gets a chart out of a Book, and it is the
// producer whose ordering ErrRowsNotOrdered relies on: IterateAccounts walks
// an avl tree keyed by code.
func rowsOf(b *journal.Book) []journal.Account {
	out := []journal.Account{}
	b.IterateAccounts(func(a journal.Account) bool {
		out = append(out, a)
		return false
	})
	return out
}

// rawDeltaSum is the quantity the whole identity rests on. It is computed here
// independently of the package so the assertion is a cross-check and not a
// tautology.
func rawDeltaSum(rows []journal.Account) int64 {
	var sum int64
	for _, a := range rows {
		sum += a.RawDelta()
	}
	return sum
}

func mustDerive(t *testing.T, rows []journal.Account) Statement {
	t.Helper()
	st, err := Derive(rows)
	if err != nil {
		t.Fatalf("Derive: %v", err)
	}
	return st
}

// mustPanicWith asserts fn panics with exactly want. A /p/ function called
// from a /p/ test crosses no realm boundary, so the panic is LOCAL and
// recover() is the right family -- Aborts* would not see it at all.
func mustPanicWith(t *testing.T, want string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q, got none", want)
		}
		err, ok := r.(error)
		if !ok || err.Error() != want {
			t.Fatalf("panic = %v, want %q", r, want)
		}
	}()
	fn()
}

func assertZero(t *testing.T, st Statement, label string) {
	t.Helper()
	if st.Rows != 0 || st.Assets != 0 || st.Liabilities != 0 || st.Equity != 0 ||
		st.CumulativeRevenue != 0 || st.CumulativeExpenses != 0 ||
		st.CumulativeNet != 0 || st.Claims != 0 || st.Abnormal != nil {
		t.Fatalf("%s: want the zero Statement on error, got %+v", label, st)
	}
}

// --- the partition --------------------------------------------------------

func TestSectionOfIsTotalOverTheFiveKinds(t *testing.T) {
	cases := []struct {
		kind journal.Kind
		want Section
	}{
		{journal.Asset, SectionAssets},
		{journal.Liability, SectionClaims},
		{journal.Equity, SectionClaims},
		{journal.Revenue, SectionPerformance},
		{journal.Expense, SectionPerformance},
	}
	if len(cases) != 5 {
		t.Fatalf("precondition lost: the partition must cover all five kinds, got %d", len(cases))
	}
	for _, c := range cases {
		got, err := SectionOf(c.kind)
		if err != nil {
			t.Fatalf("SectionOf(%v): %v", c.kind, err)
		}
		if got != c.want {
			t.Fatalf("SectionOf(%v) = %v, want %v", c.kind, got, c.want)
		}
	}
}

// TestSectionOfRejectsAnythingElse covers the trap the fail-closed choice
// exists for: journal.Kind(0).IsDebitNormal() is FALSE, so a partition built
// on IsDebitNormal alone would file the zero kind under claims and produce a
// statement that balances and misstates. The error is the only safe answer.
func TestSectionOfRejectsAnythingElse(t *testing.T) {
	for _, k := range []journal.Kind{0, 6, 7, 128, 255} {
		if _, err := SectionOf(k); err != ErrInvalidKind {
			t.Fatalf("SectionOf(%d) error = %v, want ErrInvalidKind", uint8(k), err)
		}
	}
	if journal.Kind(0).IsDebitNormal() {
		t.Fatal("precondition lost: the zero kind now reports debit-normal, so this test no longer covers the credit-normal fallthrough it was written for")
	}
}

func TestSectionValidAndString(t *testing.T) {
	cases := []struct {
		sec   Section
		valid bool
		want  string
	}{
		{SectionAssets, true, "assets"},
		{SectionClaims, true, "claims"},
		{SectionPerformance, true, "performance"},
		{0, false, "invalid"},
		{4, false, "invalid"},
		{255, false, "invalid"},
	}
	for _, c := range cases {
		if got := c.sec.Valid(); got != c.valid {
			t.Fatalf("Section(%d).Valid() = %v, want %v", uint8(c.sec), got, c.valid)
		}
		if got := c.sec.String(); got != c.want {
			t.Fatalf("Section(%d).String() = %q, want %q", uint8(c.sec), got, c.want)
		}
	}
}

// --- the figures ----------------------------------------------------------

func TestDeriveOverAnEmptyChart(t *testing.T) {
	st, err := Derive(nil)
	if err != nil {
		t.Fatalf("Derive(nil): %v", err)
	}
	if st.Rows != 0 || st.Assets != 0 || st.Claims != 0 || st.CumulativeNet != 0 {
		t.Fatalf("empty chart: got %+v", st)
	}
	if st.Abnormal == nil {
		t.Fatal("Abnormal must not be nil for a Statement from Derive, so a caller can range over it without a check")
	}
	if len(st.Abnormal) != 0 {
		t.Fatalf("Abnormal = %v, want empty", st.Abnormal)
	}
}

// TestDeriveFiguresOverABookChart hand-computes every figure from the four
// entries in newBook. The arithmetic is written out so a reader can check it
// without running the package:
//
//	Cash     1000 A  Dr 10000 + 1500          bal  11500
//	AR       1100 A  Dr  4000, Cr 1500        bal   2500
//	Payable  2000 L  Cr   700                 bal    700
//	Capital  3000 Q  Cr 10000                 bal  10000
//	Sales    4000 R  Cr  4000                 bal   4000
//	Rent     5000 X  Dr   700                 bal    700
//
//	A = 14000   L = 700   Q = 10000   R = 4000   X = 700
//	NI = 4000 - 700 = 3300
//	Claims = 700 + 10000 + 3300 = 14000
func TestDeriveFiguresOverABookChart(t *testing.T) {
	st := mustDerive(t, rowsOf(newBook(t)))

	if st.Rows != 6 {
		t.Fatalf("Rows = %d, want 6", st.Rows)
	}
	if st.Assets != 14000 {
		t.Fatalf("Assets = %d, want 14000", st.Assets)
	}
	if st.Liabilities != 700 {
		t.Fatalf("Liabilities = %d, want 700", st.Liabilities)
	}
	if st.Equity != 10000 {
		t.Fatalf("Equity = %d, want 10000", st.Equity)
	}
	if st.CumulativeRevenue != 4000 {
		t.Fatalf("CumulativeRevenue = %d, want 4000", st.CumulativeRevenue)
	}
	if st.CumulativeExpenses != 700 {
		t.Fatalf("CumulativeExpenses = %d, want 700", st.CumulativeExpenses)
	}
	if st.CumulativeNet != 3300 {
		t.Fatalf("CumulativeNet = %d, want 3300", st.CumulativeNet)
	}
	if st.Claims != 14000 {
		t.Fatalf("Claims = %d, want 14000", st.Claims)
	}
	if len(st.Abnormal) != 0 {
		t.Fatalf("Abnormal = %v, want none on a correctly classified chart", st.Abnormal)
	}
}

// TestAssetsMinusClaimsIsTheRawDeltaSum asserts the derivation itself:
//
//	Assets - Claims = A - (L + Q + (R - X)) = A - L - Q - R + X = sum RawDelta
//
// This holds over ARBITRARY rows, which is what makes it a real assertion. The
// balanced-book case is the corollary — sum RawDelta is zero there because
// totalDebits == totalCredits, and that is the whole reason Assets == Claims
// cannot fail on a Book-derived chart.
func TestAssetsMinusClaimsIsTheRawDeltaSum(t *testing.T) {
	b := newBook(t)
	rows := rowsOf(b)
	st := mustDerive(t, rows)

	if got, want := st.Assets-st.Claims, rawDeltaSum(rows); got != want {
		t.Fatalf("Assets-Claims = %d, sum RawDelta = %d: the derivation is broken", got, want)
	}
	if d, c := b.TotalDebits(), b.TotalCredits(); d != c {
		t.Fatalf("precondition lost: the fixture book is unbalanced, %d vs %d", d, c)
	}
	if got := rawDeltaSum(rows); got != 0 {
		t.Fatalf("sum RawDelta = %d over a balanced book, want 0", got)
	}

	// Arbitrary rows: the same identity, now with a non-zero offset, which a
	// Book can never produce.
	loose := []journal.Account{
		{Code: cash, Name: "Cash", Kind: journal.Asset, Debits: 500},
	}
	lst := mustDerive(t, loose)
	if got, want := lst.Assets-lst.Claims, rawDeltaSum(loose); got != want {
		t.Fatalf("over arbitrary rows: Assets-Claims = %d, sum RawDelta = %d", got, want)
	}
	if want := int64(500); lst.Assets-lst.Claims != want {
		t.Fatalf("over arbitrary rows: Assets-Claims = %d, want %d -- the offset is what makes the identity non-vacuous here", lst.Assets-lst.Claims, want)
	}
}

// TestIdentityIsVacuousOverABookChart is the test that earns the absence of a
// Balances method. The chart is miscoded — a payables account presented as an
// asset — so two of three section totals are wrong, and the identity holds
// anyway.
func TestIdentityIsVacuousOverABookChart(t *testing.T) {
	good := mustDerive(t, rowsOf(newBook(t)))
	bad := mustDerive(t, rowsOf(crossSideBook(t)))

	if bad.Assets != bad.Claims {
		t.Fatalf("the identity failed on a miscoded chart (%d vs %d), which would mean it is NOT vacuous and this test's premise is wrong", bad.Assets, bad.Claims)
	}
	if good.Assets != good.Claims {
		t.Fatalf("the identity failed on the reference chart: %d vs %d", good.Assets, good.Claims)
	}
	if bad.Assets == good.Assets {
		t.Fatalf("Assets = %d on both charts, so the miscoding did not move a figure and this fixture proves nothing", bad.Assets)
	}
	if bad.Liabilities == good.Liabilities {
		t.Fatalf("Liabilities = %d on both charts; the miscoding was meant to empty it", bad.Liabilities)
	}
	// 14000 - 700: the payables credit now nets against the asset side.
	if bad.Assets != 13300 || bad.Liabilities != 0 {
		t.Fatalf("miscoded chart: Assets = %d, Liabilities = %d, want 13300 and 0", bad.Assets, bad.Liabilities)
	}
}

// --- the census -----------------------------------------------------------

func TestCensusCatchesCrossSideMisclassification(t *testing.T) {
	st := mustDerive(t, rowsOf(crossSideBook(t)))

	if len(st.Abnormal) != 1 {
		t.Fatalf("Abnormal = %v, want exactly the miscoded account", st.Abnormal)
	}
	a := st.Abnormal[0]
	if a.Code != miscoded {
		t.Fatalf("Abnormal[0].Code = %q, want %q", a.Code, miscoded)
	}
	if a.Name != "Accounts payable" {
		t.Fatalf("Abnormal[0].Name = %q: the name is free text and is reported verbatim, which is how a reader sees the mismatch with the code", a.Name)
	}
	if a.Kind != journal.Asset {
		t.Fatalf("Abnormal[0].Kind = %v, want asset -- the census reports what the chart CLAIMS, not what it should have been", a.Kind)
	}
	if a.Balance != -700 {
		t.Fatalf("Abnormal[0].Balance = %d, want -700", a.Balance)
	}
	if st.AbnormalIn(SectionAssets) != 1 {
		t.Fatalf("AbnormalIn(assets) = %d, want 1", st.AbnormalIn(SectionAssets))
	}
}

// TestCensusCannotCatchSameSideMisclassification pins a published LIMIT. It
// fails if the package ever starts catching this case, which would mean the
// package doc and DISCOVERY.md § 4 are wrong rather than the package improved;
// the fix then is to update both, not to delete this test.
func TestCensusCannotCatchSameSideMisclassification(t *testing.T) {
	good := mustDerive(t, rowsOf(newBook(t)))
	bad := mustDerive(t, rowsOf(sameSideBook(t)))

	if len(bad.Abnormal) != 0 {
		t.Fatalf("Abnormal = %v: the census is documented as blind to a same-side misclassification", bad.Abnormal)
	}
	if bad.Liabilities == good.Liabilities || bad.Equity == good.Equity {
		t.Fatalf("precondition lost: the miscoding moved neither subtotal (L %d vs %d, Q %d vs %d), so this fixture does not exercise the blindness it names", bad.Liabilities, good.Liabilities, bad.Equity, good.Equity)
	}
	if bad.Claims != good.Claims || bad.Assets != good.Assets {
		t.Fatalf("a same-side miscoding moved a balance-sheet total (A %d vs %d, claims %d vs %d), which it must not", bad.Assets, good.Assets, bad.Claims, good.Claims)
	}
	if bad.Liabilities != 10700 || bad.Equity != 0 {
		t.Fatalf("same-side chart: L = %d, Q = %d, want 10700 and 0", bad.Liabilities, bad.Equity)
	}
}

func TestCensusDoesNotFlagAZeroBalance(t *testing.T) {
	b := journal.MustNew(8, 8)
	b.MustOpen(cash, "Cash", journal.Asset)
	b.MustOpen(sales, "Sales", journal.Revenue)
	post(t, b, 1, cash, sales, 400)
	post(t, b, 2, sales, cash, 400) // reversed by hand: both back to zero

	st := mustDerive(t, rowsOf(b))
	for _, a := range st.Abnormal {
		if a.Balance == 0 {
			t.Fatalf("a zero balance was flagged: %+v. Zero runs against nothing", a)
		}
	}
	if len(st.Abnormal) != 0 {
		t.Fatalf("Abnormal = %v, want none", st.Abnormal)
	}
}

// TestCensusFlagsALegitimateContraAccount asserts the FALSE-POSITIVE MODE,
// which the docs call "a finding to read, never a verdict". Accumulated
// depreciation is a correctly classified asset that is legitimately
// credit-balanced, and it is reported.
func TestCensusFlagsALegitimateContraAccount(t *testing.T) {
	const accumDep = "1500"
	b := journal.MustNew(8, 8)
	b.MustOpen(cash, "Cash", journal.Asset)
	b.MustOpen(accumDep, "Accumulated depreciation", journal.Asset)
	b.MustOpen(rent, "Depreciation expense", journal.Expense)
	post(t, b, 1, rent, accumDep, 250)

	st := mustDerive(t, rowsOf(b))
	if len(st.Abnormal) != 1 || st.Abnormal[0].Code != accumDep {
		t.Fatalf("Abnormal = %v, want the contra account reported", st.Abnormal)
	}
	if st.Abnormal[0].Balance != -250 {
		t.Fatalf("contra balance = %d, want -250", st.Abnormal[0].Balance)
	}
}

func TestAbnormalIsInRowOrder(t *testing.T) {
	rows := []journal.Account{
		{Code: "1000", Kind: journal.Asset, Credits: 1},
		{Code: "1100", Kind: journal.Asset, Debits: 5},
		{Code: "1200", Kind: journal.Asset, Credits: 2},
		{Code: "2000", Kind: journal.Liability, Debits: 3},
	}
	st := mustDerive(t, rows)
	want := []string{"1000", "1200", "2000"}
	if len(st.Abnormal) != len(want) {
		t.Fatalf("Abnormal = %v, want %v", st.Abnormal, want)
	}
	for i, code := range want {
		if st.Abnormal[i].Code != code {
			t.Fatalf("Abnormal[%d].Code = %q, want %q -- order must follow the rows, which ErrRowsNotOrdered forces to be ascending", i, st.Abnormal[i].Code, code)
		}
	}
}

func TestAbnormalInCountsPerSection(t *testing.T) {
	rows := []journal.Account{
		{Code: "1000", Kind: journal.Asset, Credits: 1},
		{Code: "2000", Kind: journal.Liability, Debits: 1},
		{Code: "3000", Kind: journal.Equity, Debits: 1},
		{Code: "4000", Kind: journal.Revenue, Debits: 1},
		{Code: "5000", Kind: journal.Expense, Credits: 1},
	}
	st := mustDerive(t, rows)
	if len(st.Abnormal) != 5 {
		t.Fatalf("Abnormal = %v, want all five flagged", st.Abnormal)
	}
	cases := []struct {
		sec  Section
		want int
	}{
		{SectionAssets, 1},
		{SectionClaims, 2},
		{SectionPerformance, 2},
		{0, 0},
		{9, 0},
	}
	for _, c := range cases {
		if got := st.AbnormalIn(c.sec); got != c.want {
			t.Fatalf("AbnormalIn(%v) = %d, want %d", c.sec, got, c.want)
		}
	}
}

// TestAbnormalInCountsAnInvalidKindInNoSection covers the hand-built Statement
// the method's doc names. Derive cannot produce one, and the count must not
// silently file it somewhere.
func TestAbnormalInCountsAnInvalidKindInNoSection(t *testing.T) {
	st := Statement{Abnormal: []Abnormal{
		{Code: "1000", Kind: journal.Asset, Balance: -1},
		{Code: "9999", Kind: journal.Kind(0), Balance: -1},
		{Code: "zzzz", Kind: journal.Kind(200), Balance: -1},
	}}
	total := st.AbnormalIn(SectionAssets) + st.AbnormalIn(SectionClaims) + st.AbnormalIn(SectionPerformance)
	if total != 1 {
		t.Fatalf("sections total %d of 3 rows, want 1: the two invalid kinds belong to no section", total)
	}
}

func TestSectionTotal(t *testing.T) {
	st := mustDerive(t, rowsOf(newBook(t)))
	cases := []struct {
		sec  Section
		want int64
	}{
		{SectionAssets, 14000},
		{SectionClaims, 14000},
		{SectionPerformance, 3300},
	}
	for _, c := range cases {
		got, err := st.SectionTotal(c.sec)
		if err != nil {
			t.Fatalf("SectionTotal(%v): %v", c.sec, err)
		}
		if got != c.want {
			t.Fatalf("SectionTotal(%v) = %d, want %d", c.sec, got, c.want)
		}
	}
	for _, sec := range []Section{0, 4, 255} {
		if _, err := st.SectionTotal(sec); err != ErrInvalidSection {
			t.Fatalf("SectionTotal(%d) error = %v, want ErrInvalidSection", uint8(sec), err)
		}
	}
	// The performance total is the bottom line, not the sum of its parts.
	if got, _ := st.SectionTotal(SectionPerformance); got == st.CumulativeRevenue+st.CumulativeExpenses {
		t.Fatalf("SectionTotal(performance) = %d, which equals revenue+expenses: the bottom line is the DIFFERENCE", got)
	}

	// The three cases above are the FILE HEADER'S OWN FAILURE MODE, one level
	// down, and the mutation sweep is what found it: a derived statement always
	// has Assets == Claims — that is the vacuous identity — so the assets and
	// claims arms of SectionTotal's switch can be swapped and every figure
	// still reads 14000. Both swaps were UNCAUGHT by the loop above.
	//
	// Pulling the figures apart needs a Statement built by hand, which is a
	// legitimate subject rather than a trick: Statement is a plain struct with
	// exported fields, and AbnormalIn's own doc already reasons about a
	// hand-built one. Derive cannot produce a statement where these differ,
	// which is exactly why Derive cannot be the witness here.
	hand := Statement{
		Assets:             11,
		Liabilities:        2,
		Equity:             3,
		CumulativeRevenue:  44,
		CumulativeExpenses: 55,
		CumulativeNet:      33,
		Claims:             22,
	}
	for _, c := range []struct {
		sec  Section
		want int64
	}{
		{SectionAssets, 11},
		{SectionClaims, 22},
		{SectionPerformance, 33},
	} {
		got, err := hand.SectionTotal(c.sec)
		if err != nil {
			t.Fatalf("hand SectionTotal(%v): %v", c.sec, err)
		}
		if got != c.want {
			t.Fatalf("hand SectionTotal(%v) = %d, want %d: each arm must return its OWN field", c.sec, got, c.want)
		}
	}
	// And no arm returns a component of the section it names.
	for _, bad := range []int64{hand.Liabilities, hand.Equity, hand.CumulativeRevenue, hand.CumulativeExpenses} {
		for _, sec := range []Section{SectionAssets, SectionClaims, SectionPerformance} {
			if got, _ := hand.SectionTotal(sec); got == bad {
				t.Fatalf("SectionTotal(%v) = %d, which is a component rather than the section total", sec, got)
			}
		}
	}
}

// --- refusals -------------------------------------------------------------

func TestDeriveRejectsUnorderedRows(t *testing.T) {
	cases := []struct {
		name string
		rows []journal.Account
	}{
		{"descending", []journal.Account{
			{Code: "2000", Kind: journal.Liability},
			{Code: "1000", Kind: journal.Asset},
		}},
		{"duplicate code", []journal.Account{
			{Code: "1000", Kind: journal.Asset, Debits: 5},
			{Code: "1000", Kind: journal.Asset, Debits: 7},
		}},
		{"empty code first", []journal.Account{
			{Code: "", Kind: journal.Asset},
		}},
		{"empty code later", []journal.Account{
			{Code: "1000", Kind: journal.Asset},
			{Code: "", Kind: journal.Asset},
		}},
	}
	for _, c := range cases {
		st, err := Derive(c.rows)
		if err != ErrRowsNotOrdered {
			t.Fatalf("%s: error = %v, want ErrRowsNotOrdered", c.name, err)
		}
		assertZero(t, st, c.name)
	}
}

// TestDuplicateCodeWouldDoubleCount is why the ordering precondition is not
// merely cosmetic: the same rows in ascending order with distinct codes are
// accepted and summed, so an accepted duplicate would silently double a
// balance.
func TestDuplicateCodeWouldDoubleCount(t *testing.T) {
	distinct := []journal.Account{
		{Code: "1000", Kind: journal.Asset, Debits: 5},
		{Code: "1001", Kind: journal.Asset, Debits: 7},
	}
	st := mustDerive(t, distinct)
	if st.Assets != 12 {
		t.Fatalf("Assets = %d, want 12", st.Assets)
	}
	dup := []journal.Account{
		{Code: "1000", Kind: journal.Asset, Debits: 5},
		{Code: "1000", Kind: journal.Asset, Debits: 7},
	}
	if _, err := Derive(dup); err != ErrRowsNotOrdered {
		t.Fatalf("a duplicate code must be refused, got %v -- otherwise this would report Assets 12 for one account", err)
	}
}

func TestDeriveRejectsAnInvalidKind(t *testing.T) {
	for _, k := range []journal.Kind{0, 6, 255} {
		rows := []journal.Account{
			{Code: "1000", Kind: journal.Asset, Debits: 1},
			{Code: "2000", Kind: k, Credits: 1},
		}
		st, err := Derive(rows)
		if err != ErrInvalidKind {
			t.Fatalf("kind %d: error = %v, want ErrInvalidKind", uint8(k), err)
		}
		assertZero(t, st, "invalid kind")
	}
}

func TestDeriveRejectsNegativeColumns(t *testing.T) {
	cases := []struct {
		name string
		row  journal.Account
	}{
		{"negative debits", journal.Account{Code: "1000", Kind: journal.Asset, Debits: -1}},
		{"negative credits", journal.Account{Code: "1000", Kind: journal.Asset, Credits: -1}},
	}
	for _, c := range cases {
		st, err := Derive([]journal.Account{c.row})
		if err != ErrNegativeTotals {
			t.Fatalf("%s: error = %v, want ErrNegativeTotals", c.name, err)
		}
		assertZero(t, st, c.name)
	}
}

// TestNegativeColumnsWouldWrapTheBalance is the reason the check exists, and
// it measures the wrap rather than arguing about it: journal.Account.Balance
// subtracts with no check of its own, so the refused row's balance is already
// a wrapped number before any arithmetic in this package runs.
func TestNegativeColumnsWouldWrapTheBalance(t *testing.T) {
	bad := journal.Account{Code: "1000", Kind: journal.Asset, Debits: maxI64, Credits: -1}
	if got := bad.Balance(); got >= 0 {
		t.Fatalf("Balance() = %d: journal now checks this subtraction, so the precondition this package's error documents has changed", got)
	}
	if _, err := Derive([]journal.Account{bad}); err != ErrNegativeTotals {
		t.Fatalf("error = %v, want ErrNegativeTotals", err)
	}
	// With both columns non-negative the subtraction cannot wrap: the widest
	// result is +maxI64 and the narrowest is -maxI64.
	hi := journal.Account{Code: "1000", Kind: journal.Asset, Debits: maxI64}
	lo := journal.Account{Code: "1000", Kind: journal.Asset, Credits: maxI64}
	if hi.Balance() != maxI64 || lo.Balance() != -maxI64 {
		t.Fatalf("bounds: hi = %d, lo = %d", hi.Balance(), lo.Balance())
	}
}

func TestDeriveRejectsTooManyRows(t *testing.T) {
	st, err := Derive(make([]journal.Account, MaxRows+1))
	if err != ErrTooManyRows {
		t.Fatalf("error = %v, want ErrTooManyRows", err)
	}
	assertZero(t, st, "too many rows")
	if MaxRows != journal.MaxAccountsLimit {
		t.Fatalf("MaxRows = %d, journal.MaxAccountsLimit = %d: the bound is journal's by definition", MaxRows, journal.MaxAccountsLimit)
	}
	// The rows above are all zero-valued, so every one of them is invalid.
	// ErrTooManyRows rather than ErrRowsNotOrdered proves the length check
	// runs BEFORE the loop, which is what keeps the bound a bound.
}

func TestDeriveOverflow(t *testing.T) {
	cases := []struct {
		name string
		rows []journal.Account
	}{
		{"assets", []journal.Account{
			{Code: "1000", Kind: journal.Asset, Debits: maxI64},
			{Code: "1001", Kind: journal.Asset, Debits: maxI64},
		}},
		{"liabilities", []journal.Account{
			{Code: "2000", Kind: journal.Liability, Credits: maxI64},
			{Code: "2001", Kind: journal.Liability, Credits: maxI64},
		}},
		{"equity", []journal.Account{
			{Code: "3000", Kind: journal.Equity, Credits: maxI64},
			{Code: "3001", Kind: journal.Equity, Credits: maxI64},
		}},
		{"revenue", []journal.Account{
			{Code: "4000", Kind: journal.Revenue, Credits: maxI64},
			{Code: "4001", Kind: journal.Revenue, Credits: maxI64},
		}},
		{"expenses", []journal.Account{
			{Code: "5000", Kind: journal.Expense, Debits: maxI64},
			{Code: "5001", Kind: journal.Expense, Debits: maxI64},
		}},
		// NI = R - X with X negative: the subtraction, which is not
		// checkedAdd(R, -X) because negating would wrap first.
		{"cumulative net", []journal.Account{
			{Code: "4000", Kind: journal.Revenue, Credits: maxI64},
			{Code: "5000", Kind: journal.Expense, Credits: maxI64},
		}},
		// L + Q, the first claims add.
		{"claims, L+Q", []journal.Account{
			{Code: "2000", Kind: journal.Liability, Credits: maxI64},
			{Code: "3000", Kind: journal.Equity, Credits: maxI64},
		}},
		// (L+Q) + NI, the second claims add.
		{"claims, +NI", []journal.Account{
			{Code: "2000", Kind: journal.Liability, Credits: maxI64},
			{Code: "4000", Kind: journal.Revenue, Credits: 1},
		}},

		// --- the NEGATIVE direction of the same three call sites.
		//
		// Every case above drives checkedAdd with b > 0, so a checkedAdd that
		// tests only `b > 0 && sum < a` is green over all eight of them. A
		// chart whose accounts carry abnormal balances drives b < 0, and that
		// is not a contrived state: the census exists precisely because real
		// charts hold them. Measured — these three are what a mutation of the
		// `(b < 0 && sum > a)` disjunct fails on, and nothing else here was.
		{"assets, negative direction", []journal.Account{
			{Code: "1000", Kind: journal.Asset, Credits: maxI64},
			{Code: "1001", Kind: journal.Asset, Credits: maxI64},
		}},
		{"claims L+Q, negative direction", []journal.Account{
			{Code: "2000", Kind: journal.Liability, Debits: maxI64},
			{Code: "3000", Kind: journal.Equity, Debits: maxI64},
		}},
		// L is -2 and NI is -maxI64, so the second claims add lands one short
		// of minI64. -1 would be exactly representable and would NOT overflow.
		{"claims +NI, negative direction", []journal.Account{
			{Code: "2000", Kind: journal.Liability, Debits: 2},
			{Code: "4000", Kind: journal.Revenue, Debits: maxI64},
		}},

		// X == minI64 EXACTLY, which takes two expense rows to reach because
		// one column cannot hold it: -maxI64 then -1. checkedSub(0, minI64)
		// must refuse, and the form that cannot is checkedAdd(0, -minI64) --
		// -minI64 wraps to minI64, the sum is minI64, and both disjuncts of
		// checkedAdd's test are false, so it reports no overflow and a realm
		// publishes minI64 as its bottom line.
		{"cumulative net, expenses at minI64", []journal.Account{
			{Code: "5000", Kind: journal.Expense, Credits: maxI64},
			{Code: "5001", Kind: journal.Expense, Credits: 1},
		}},
	}
	for _, c := range cases {
		st, err := Derive(c.rows)
		if err != ErrOverflow {
			t.Fatalf("%s: error = %v, want ErrOverflow", c.name, err)
		}
		assertZero(t, st, c.name)
	}
}

// TestNoOverflowAtTheBoundary is the positive control for the eight cases
// above: a single row at maxI64 is representable and must be reported, or the
// overflow checks would be passing by refusing everything large.
func TestNoOverflowAtTheBoundary(t *testing.T) {
	st := mustDerive(t, []journal.Account{
		{Code: "1000", Kind: journal.Asset, Debits: maxI64},
	})
	if st.Assets != maxI64 {
		t.Fatalf("Assets = %d, want maxI64", st.Assets)
	}
	st = mustDerive(t, []journal.Account{
		{Code: "2000", Kind: journal.Liability, Credits: maxI64},
	})
	if st.Claims != maxI64 {
		t.Fatalf("Claims = %d, want maxI64", st.Claims)
	}
}

// TestExpensesJustInsideMinI64Derive is the non-vacuity control for the
// "cumulative net, expenses at minI64" case above. That case is only about
// checkedSub if its two rows really do accumulate to minI64; if they were
// refused earlier, the case would pass for an unrelated reason and prove
// nothing — the failure mode the suite's own header names.
func TestExpensesJustInsideMinI64Derive(t *testing.T) {
	st := mustDerive(t, []journal.Account{
		{Code: "5000", Kind: journal.Expense, Credits: maxI64},
	})
	if st.CumulativeExpenses != -maxI64 {
		t.Fatalf("CumulativeExpenses = %d, want -maxI64", st.CumulativeExpenses)
	}
	if st.CumulativeNet != maxI64 {
		t.Fatalf("CumulativeNet = %d, want maxI64: R - X with X negative", st.CumulativeNet)
	}
	// The refused case adds one more unit of expense, landing X on minI64
	// exactly — the one value for which a - b and checkedAdd(a, -b) differ.
	if st.CumulativeExpenses-1 != minI64 {
		t.Fatalf("precondition: X-1 = %d, want minI64", st.CumulativeExpenses-1)
	}
}

// --- purity ---------------------------------------------------------------

func TestDeriveIsPure(t *testing.T) {
	rows := rowsOf(newBook(t))
	a := mustDerive(t, rows)
	b := mustDerive(t, rows)
	if a.Assets != b.Assets || a.Claims != b.Claims || a.CumulativeNet != b.CumulativeNet || a.Rows != b.Rows {
		t.Fatalf("two calls over the same rows disagree: %+v vs %+v", a, b)
	}

	// The returned slice is freshly allocated, so a caller owns it and
	// cannot reach a later call's result through it.
	miscodedRows := rowsOf(crossSideBook(t))
	first := mustDerive(t, miscodedRows)
	if len(first.Abnormal) != 1 {
		t.Fatalf("precondition lost: Abnormal = %v, want one row to mutate", first.Abnormal)
	}
	first.Abnormal[0].Code = "clobbered"
	second := mustDerive(t, miscodedRows)
	if second.Abnormal[0].Code != miscoded {
		t.Fatalf("Abnormal[0].Code = %q after the caller mutated a previous result: the slice is shared", second.Abnormal[0].Code)
	}

	// Derive must not touch the rows it was given either.
	if got := rowsOf(crossSideBook(t)); got[2].Credits != miscodedRows[2].Credits {
		t.Fatalf("Derive mutated its input: %+v", miscodedRows[2])
	}
}

func TestMustDerive(t *testing.T) {
	st := MustDerive(rowsOf(newBook(t)))
	if st.Assets != 14000 {
		t.Fatalf("MustDerive: Assets = %d, want 14000", st.Assets)
	}
	mustPanicWith(t, "statements: rows must be in strictly ascending code order", func() {
		MustDerive([]journal.Account{
			{Code: "2000", Kind: journal.Liability},
			{Code: "1000", Kind: journal.Asset},
		})
	})
	mustPanicWith(t, "statements: unknown account kind", func() {
		MustDerive([]journal.Account{{Code: "1000", Kind: journal.Kind(0)}})
	})
}

// --- the cumulative claim -------------------------------------------------

// TestNetIsCumulativeAcrossAClose asserts from BEHAVIOUR what the package doc
// asserts in prose: journal.Close is a backdating seal and sweeps no nominal
// account into equity. Revenue keeps accumulating across it and equity does
// not move, so the income statement this package derives is
// inception-to-date and there is no period version available.
func TestNetIsCumulativeAcrossAClose(t *testing.T) {
	b := newBook(t)
	before := mustDerive(t, rowsOf(b))

	b.MustClose(4) // seal everything up to and including the fixture's entries
	post(t, b, 5, cash, sales, 2500)
	after := mustDerive(t, rowsOf(b))

	if after.CumulativeRevenue != before.CumulativeRevenue+2500 {
		t.Fatalf("CumulativeRevenue = %d, want %d: revenue must accumulate across a close", after.CumulativeRevenue, before.CumulativeRevenue+2500)
	}
	if after.Equity != before.Equity {
		t.Fatalf("Equity moved from %d to %d across a Close: journal would have to be sweeping nominal accounts, and the package doc says it does not", before.Equity, after.Equity)
	}
	if after.Rows != before.Rows {
		t.Fatalf("Rows = %d, want %d: a close must not add a retained-earnings account", after.Rows, before.Rows)
	}
	if after.CumulativeNet != before.CumulativeNet+2500 {
		t.Fatalf("CumulativeNet = %d, want %d", after.CumulativeNet, before.CumulativeNet+2500)
	}
	// And the identity still holds, still vacuously.
	if after.Assets != after.Claims {
		t.Fatalf("after the close: Assets %d != Claims %d", after.Assets, after.Claims)
	}
}
