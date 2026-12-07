package statements

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	stmt "gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/statements"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2"
)

// HARNESS NOTES. Carried from the r/books suite, which carried them from
// invoices, payroll and crowdfund. Two of them bite harder here than there,
// because this is the first suite in the portfolio that drives TWO first-party
// realms in one test:
//
//   - testing.SetRealm records the override per FRAME INDEX. Stage the caller
//     INLINE in the test function's own frame, or inside a helper that stages
//     and calls in one frame of its own. Every call helper below is that
//     shape. Staging inside a uassert closure does not take.
//
//   - Realm globals PERSIST across tests in one run, in BOTH realms. r/books
//     has no delete path at all and neither does this realm — a published
//     statement is permanent — so there is no begin()/tidy() pair to be had.
//     EVERY TEST THEREFORE GETS ITS OWN OWNER ADDRESS. That is not tidiness:
//     books.OpenBook aborts on a second call for the same address, and
//     sequence numbers here are per owner and monotone, so two tests sharing
//     an owner would make the later one's result depend on test ordering.
//
//   - Total() and r/books' Books() are global and monotone for the same
//     reason, so both are asserted in DELTA form only. An absolute assertion
//     would pass today and break the moment a test is added above it.
//
//   - The SEND envelope is process-global: a staged envelope must be cleared
//     with SetOriginSend(nil) before the next call, or refuseCoins fires on an
//     unrelated assertion and the test reports the harness leak as the guard
//     working.
//
//   - Aborts* vs Panics* is chosen by WHERE THE PANIC ORIGINATES relative to
//     the nearest realm boundary — NOT by the call shape in this frame, and
//     this note said the opposite until the first run disproved it. The rule
//     that holds, measured here:
//
//     Publish is invoked as Publish(cross(cur)) and crosses, so its refusal
//     is an ABORT. A panic raised in THIS realm's own code — parseSection's
//     fail-closed switch, mustRecord's unknown-statement refusal — never
//     leaves the package and is a local PANIC.
//
//     The one that is not obvious: an accessor like CurrentRows takes no
//     realm parameter and is an ordinary local call from this frame, yet its
//     refusal originates inside r/books and arrives as an ABORT. Calling an
//     exported /r/ function across a package boundary is itself a realm
//     crossing — borrow rule #1, the declaring-realm borrow, sets m.Realm to
//     r/books for the duration — so recover() in this frame never sees it and
//     Panics* reports a hard failure with the message plainly visible in the
//     stacktrace. The misleading part is that the call shape is identical to
//     a genuinely local one; only the function's DECLARING package differs.
//
//     So: grep for which family a sibling accessor uses and you will copy the
//     wrong one. Ask instead which package raises the panic.
//
//   - A panic caught by uassert does NOT roll back realm globals, whereas
//     on-chain the whole transaction reverts. Every refusal asserted below is
//     strictly before this realm writes, or asserts the untouched state
//     directly rather than relying on a rollback that does not happen here.
//     That is r/inventory's finding Y1.

func addr(label string) address { return testutils.TestAddress(label) }

// --- call helpers: one frame each, staging and calling together ---

func openBookAs(cur realm, from address) {
	testing.SetRealm(testing.NewUserRealm(from))
	books.OpenBook(cross(cur))
}

func acctAs(cur realm, from address, code, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	books.OpenAccount(cross(cur), code, name)
}

func postAs(cur realm, from address, debit, credit string, amount int64, memo string) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return books.PostSimple(cross(cur), debit, credit, amount, memo)
}

func closeAs(cur realm, from address, through int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	books.CloseThrough(cross(cur), through)
}

func publishAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Publish(cross(cur))
}

// --- fixtures ---
//
// All three build the SAME FOUR ENTRIES over a six-account chart and differ
// only in one account's code, which in r/books is the only thing that decides
// a kind. They are the realm-level mirrors of p/statements' own three
// fixtures, driven through the real ledger instead of a journal.Book, so a
// figure asserted in both suites is asserted against two independent paths to
// the same rows.
//
// Hand-computed for `chart`, not read back from the code under test:
//
//	1000 Cash     D 11500 C     0  bal  11500   asset
//	1100 AR       D  4000 C  1500  bal   2500   asset
//	2000 Payable  D     0 C   700  bal    700   liability
//	3000 Capital  D     0 C 10000  bal  10000   equity
//	4000 Sales    D     0 C  4000  bal   4000   revenue
//	5000 Rent     D   700 C     0  bal    700   expense
//
//	Assets 14000  Liabilities 700  Equity 10000
//	CumulativeRevenue 4000  CumulativeExpenses 700  CumulativeNet 3300
//	Claims 700 + 10000 + 3300 = 14000        Rows 6   Abnormal 0

const (
	wantAssets   int64 = 14000
	wantLiabs    int64 = 700
	wantEquity   int64 = 10000
	wantRevenue  int64 = 4000
	wantExpenses int64 = 700
	wantNet      int64 = 3300
	wantClaims   int64 = 14000
	wantRows     int   = 6
)

// entries posts the four entries every fixture shares. payable is the code to
// credit the rent accrual to, which is the only thing the three fixtures vary.
func entries(cur realm, o address, payable string) {
	postAs(cur, o, "1000", "3000", 10000, "opening capital")
	postAs(cur, o, "1100", "4000", 4000, "invoice raised")
	postAs(cur, o, "1000", "1100", 1500, "invoice part-settled")
	postAs(cur, o, "5000", payable, 700, "rent accrued")
}

// chart is the correct six-account chart.
func chart(cur realm, label string) address {
	o := addr(label)
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1100", "Accounts receivable")
	acctAs(cur, o, "2000", "Accounts payable")
	acctAs(cur, o, "3000", "Owner capital")
	acctAs(cur, o, "4000", "Sales")
	acctAs(cur, o, "5000", "Rent expense")
	entries(cur, o, "2000")
	return o
}

// crossSideChart codes the payables account 1200, which is an ASSET in
// r/books' scheme. The book is legal, balanced and perfectly self-consistent;
// the account's NAME still says payable and nothing anywhere checks a name.
// This is the misclassification the census catches.
//
//	Assets 14000 - 700 = 13300   Liabilities 0   Claims 0 + 10000 + 3300
func crossSideChart(cur realm, label string) address {
	o := addr(label)
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1100", "Accounts receivable")
	acctAs(cur, o, "1200", "Accounts payable")
	acctAs(cur, o, "3000", "Owner capital")
	acctAs(cur, o, "4000", "Sales")
	acctAs(cur, o, "5000", "Rent expense")
	entries(cur, o, "1200")
	return o
}

// sameSideChart codes owner capital 2500, which is a LIABILITY: a
// misclassification that stays on the credit-normal side. Every balance keeps
// its normal sign, so the census is EMPTY and Assets and Claims are unmoved.
// This is the hole the census cannot close.
//
//	Liabilities 700 + 10000 = 10700   Equity 0   Claims 10700 + 0 + 3300
func sameSideChart(cur realm, label string) address {
	o := addr(label)
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1100", "Accounts receivable")
	acctAs(cur, o, "2000", "Accounts payable")
	acctAs(cur, o, "2500", "Owner capital")
	acctAs(cur, o, "4000", "Sales")
	acctAs(cur, o, "5000", "Rent expense")
	postAs(cur, o, "1000", "2500", 10000, "opening capital")
	postAs(cur, o, "1100", "4000", 4000, "invoice raised")
	postAs(cur, o, "1000", "1100", 1500, "invoice part-settled")
	postAs(cur, o, "5000", "2000", 700, "rent accrued")
	return o
}

// ---------------------------------------------------------------------------
// The derivation
// ---------------------------------------------------------------------------

func TestPublishDerivesEveryFigureFromTheLedger(cur realm, t *testing.T) {
	o := chart(cur, "stpub1")

	seq := publishAs(cur, o)
	uassert.Equal(t, int64(1), seq, "a publisher's first statement is 1")
	uassert.True(t, Has(o, seq))
	uassert.Equal(t, Height(), PublishedAt(o, seq))
	uassert.Equal(t, wantRows, Rows(o, seq))

	a, l, q, net, claims := BalanceSheet(o, seq)
	uassert.Equal(t, wantAssets, a)
	uassert.Equal(t, wantLiabs, l)
	uassert.Equal(t, wantEquity, q)
	uassert.Equal(t, wantNet, net)
	uassert.Equal(t, wantClaims, claims)

	r, x, net2 := IncomeStatement(o, seq)
	uassert.Equal(t, wantRevenue, r)
	uassert.Equal(t, wantExpenses, x)
	uassert.Equal(t, wantNet, net2, "the net must be the same figure in both statements")

	uassert.Equal(t, 0, AbnormalCount(o, seq), "a correct chart has an empty census")

	// The reconciling line is not decoration: liabilities + equity alone is
	// short of assets by exactly the cumulative net, because nothing in this
	// stack closes a nominal account into equity.
	uassert.Equal(t, wantAssets, l+q+net)
	uassert.False(t, l+q == a,
		"precondition: the net must be non-zero, or the reconciling line is untested")
}

// The figures must be the ones the LEDGER holds, not merely internally
// consistent ones. This walks r/books account by account and rebuilds each
// section total from its own reads, so a transcription error in chartOf -- a
// swapped column, a skipped code -- fails here rather than passing by
// agreeing with itself.
func TestTheSectionTotalsAgreeWithTheLedgerReadAccountByAccount(cur realm, t *testing.T) {
	o := chart(cur, "stledger")
	seq := publishAs(cur, o)

	var a, l, q, r, x int64
	for _, code := range books.Codes(o, "", books.MaxAccountsPerBook) {
		_, kind, _, _, bal := books.AccountInfo(o, code)
		switch kind {
		case "asset":
			a += bal
		case "liability":
			l += bal
		case "equity":
			q += bal
		case "revenue":
			r += bal
		case "expense":
			x += bal
		default:
			t.Errorf("unexpected kind %q for %s", kind, code)
		}
	}

	gotA, gotL, gotQ, _, _ := BalanceSheet(o, seq)
	gotR, gotX, gotNet := IncomeStatement(o, seq)
	uassert.Equal(t, a, gotA)
	uassert.Equal(t, l, gotL)
	uassert.Equal(t, q, gotQ)
	uassert.Equal(t, r, gotR)
	uassert.Equal(t, x, gotX)
	uassert.Equal(t, r-x, gotNet)
}

// The identity Assets == Claims is VACUOUS over any chart this ledger can
// produce, and the honest way to pin that is to show it surviving a chart
// miscoded on purpose rather than to assert it over a correct one and read
// green. A check that cannot fail is the thing this product exists not to
// ship; see p/statements' package doc for the algebra.
func TestTheBalanceSheetIdentityIsVacuousOverThisLedger(cur realm, t *testing.T) {
	for _, f := range []struct {
		label string
		build func(realm, string) address
	}{
		{"correct", chart},
		{"crossSide", crossSideChart},
		{"sameSide", sameSideChart},
	} {
		o := f.build(cur, "stvac"+f.label)
		seq := publishAs(cur, o)
		a, _, _, _, claims := BalanceSheet(o, seq)
		uassert.Equal(t, a, claims,
			"assets must equal claims for the "+f.label+" chart too")
	}

	// And the figures DIFFER between them, or the assertions above would hold
	// trivially over three identical statements.
	correct, _, _, _, _ := BalanceSheet(addr("stvaccorrect"), 1)
	crossed, _, _, _, _ := BalanceSheet(addr("stvaccrossSide"), 1)
	uassert.False(t, correct == crossed,
		"precondition: the correct and cross-side charts must report different assets")
}

// ---------------------------------------------------------------------------
// The census
// ---------------------------------------------------------------------------

func TestCensusCatchesACrossSideMiscoding(cur realm, t *testing.T) {
	o := crossSideChart(cur, "stcross")
	seq := publishAs(cur, o)

	a, l, q, net, claims := BalanceSheet(o, seq)
	uassert.Equal(t, int64(13300), a, "the payables balance is netted against assets")
	uassert.Equal(t, int64(0), l, "nothing was coded 2xxx, so there are no liabilities")
	uassert.Equal(t, wantEquity, q)
	uassert.Equal(t, wantNet, net)
	uassert.Equal(t, int64(13300), claims)
	uassert.Equal(t, wantRows, Rows(o, seq), "the chart is still six accounts")

	uassert.Equal(t, 1, AbnormalCount(o, seq))
	code, name, kind, section, bal := AbnormalAt(o, seq, 0)
	uassert.Equal(t, "1200", code)
	uassert.Equal(t, "Accounts payable", name,
		"the NAME still says payable; nothing checks a name")
	uassert.Equal(t, "asset", kind)
	uassert.Equal(t, "assets", section)
	uassert.Equal(t, int64(-700), bal)

	uassert.Equal(t, 1, AbnormalIn(o, seq, "assets"))
	uassert.Equal(t, 0, AbnormalIn(o, seq, "claims"))
	uassert.Equal(t, 0, AbnormalIn(o, seq, "performance"))
}

// The published ceiling, asserted as behaviour. A same-side miscoding moves
// both subtotals and leaves every balance normally-signed, so the census is
// empty and Assets and Claims are UNMOVED from the correct chart's. Nothing in
// this portfolio detects it. p/journal's obligation 7 is narrowed, not closed.
func TestCensusCannotCatchASameSideMiscoding(cur realm, t *testing.T) {
	o := sameSideChart(cur, "stsame")
	seq := publishAs(cur, o)

	uassert.Equal(t, 0, AbnormalCount(o, seq),
		"this is the hole: a same-side miscoding raises no census row")

	a, l, q, net, claims := BalanceSheet(o, seq)
	uassert.Equal(t, wantAssets, a, "assets are unmoved from the correct chart")
	uassert.Equal(t, wantClaims, claims, "and so are claims")
	uassert.Equal(t, int64(10700), l, "capital has been absorbed into liabilities")
	uassert.Equal(t, int64(0), q, "and equity reads zero")
	uassert.Equal(t, wantNet, net)

	// The only visible difference from a correct chart is the split, and a
	// reader has no way to know which split is right.
	uassert.False(t, l == wantLiabs,
		"precondition: the liabilities figure must differ, or nothing was miscoded")
}

func TestAbnormalAtRefusesAnIndexOutsideTheCensus(cur realm, t *testing.T) {
	o := crossSideChart(cur, "stcensusidx")
	seq := publishAs(cur, o)

	uassert.PanicsContains(t, cur, "no census row 1",
		func() { AbnormalAt(o, seq, 1) })
	uassert.PanicsContains(t, cur, "no census row -1",
		func() { AbnormalAt(o, seq, -1) })

	// And the message names the size, so a reader is not left guessing.
	uassert.PanicsContains(t, cur, "this statement has 1",
		func() { AbnormalAt(o, seq, 9) })
}

func TestAZeroBalanceIsNotAbnormal(cur realm, t *testing.T) {
	o := addr("stzero")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "3000", "Capital")
	acctAs(cur, o, "4000", "Sales")
	postAs(cur, o, "1000", "3000", 500, "in")
	postAs(cur, o, "3000", "1000", 500, "straight back out")

	seq := publishAs(cur, o)
	a, _, q, _, _ := BalanceSheet(o, seq)
	uassert.Equal(t, int64(0), a)
	uassert.Equal(t, int64(0), q)
	uassert.Equal(t, 3, Rows(o, seq), "the untouched Sales account is still a row")
	uassert.Equal(t, 0, AbnormalCount(o, seq),
		"zero runs against nothing; only a NEGATIVE balance is abnormal")
}

// ---------------------------------------------------------------------------
// Authorization, custody and refusals
// ---------------------------------------------------------------------------

// There is no owner parameter on Publish, so there is no address to forge.
// This asserts the consequence rather than the absence: a second address with
// its own empty book publishes nothing, and the first address's chart is
// unreachable from it.
func TestPublishIsOwnerScopedWithNoOwnerParameter(cur realm, t *testing.T) {
	victim := chart(cur, "stscopev")
	attacker := addr("stscopea")
	openBookAs(cur, attacker)

	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsContains(t, cur, "no accounts",
		func() { Publish(cross(cur)) })
	uassert.Equal(t, 0, Count(attacker),
		"the refusal must not have written a statement")

	// The victim's own chart is intact and publishable by the victim.
	seq := publishAs(cur, victim)
	a, _, _, _, _ := BalanceSheet(victim, seq)
	uassert.Equal(t, wantAssets, a)

	// And an attacker who builds a chart of their own publishes a statement
	// about THEIR book, carrying none of the victim's figures. Two accounts,
	// because r/books refuses a posting whose debit and credit codes are equal
	// ("debit and credit accounts must differ") -- a one-account book cannot be
	// posted to at all.
	acctAs(cur, attacker, "1000", "Cash")
	acctAs(cur, attacker, "3000", "Capital")
	postAs(cur, attacker, "1000", "3000", 42, "their own capital")
	aseq := publishAs(cur, attacker)

	aAssets, aLiabs, aEquity, aNet, aClaims := BalanceSheet(attacker, aseq)
	uassert.Equal(t, int64(42), aAssets, "the attacker's own assets")
	uassert.Equal(t, int64(0), aLiabs)
	uassert.Equal(t, int64(42), aEquity)
	uassert.Equal(t, int64(0), aNet)
	uassert.Equal(t, int64(42), aClaims)
	uassert.Equal(t, 2, Rows(attacker, aseq))

	// The victim's frozen statement is untouched by any of it, and the two
	// sequence spaces are independent: both are statement 1.
	va, _, _, _, _ := BalanceSheet(victim, seq)
	uassert.Equal(t, wantAssets, va, "the victim's statement did not move")
	uassert.Equal(t, int64(1), seq)
	uassert.Equal(t, int64(1), aseq)
}

func TestPublishRequiresABook(cur realm, t *testing.T) {
	nobody := addr("stnobook")
	testing.SetRealm(testing.NewUserRealm(nobody))
	uassert.AbortsContains(t, cur, "no book for",
		func() { Publish(cross(cur)) })
	uassert.Equal(t, 0, Count(nobody))
}

func TestPublishRefusesAnEmptyChart(cur realm, t *testing.T) {
	o := addr("stempty")
	openBookAs(cur, o)
	uassert.True(t, books.HasBook(o), "precondition: the book exists")
	uassert.Equal(t, 0, books.Accounts(o), "precondition: and holds no account")

	before := Total()
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "nothing to report on",
		func() { Publish(cross(cur)) })
	uassert.Equal(t, 0, Count(o))
	uassert.Equal(t, before, Total(), "the global count must not have moved")
}

// This realm has no withdrawal path, so accepted coins would be stranded
// permanently. Refusing is the only correct behaviour and it has to hold on
// the one mutating entrypoint there is.
func TestPublishRefusesCoins(cur realm, t *testing.T) {
	o := chart(cur, "stcoins")
	before := Total()

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1)))
	uassert.AbortsContains(t, cur, "holds no coins and has no withdrawal path",
		func() { Publish(cross(cur)) })
	testing.SetOriginSend(nil)

	uassert.Equal(t, 0, Count(o), "nothing may have been published")
	uassert.Equal(t, before, Total())

	// A zero send is not a send: the guard tests the envelope's LENGTH, and an
	// empty envelope must let a legitimate publication through.
	seq := publishAs(cur, o)
	uassert.Equal(t, int64(1), seq)
}

// ---------------------------------------------------------------------------
// Sequences and counts
// ---------------------------------------------------------------------------

func TestSequencesArePerOwnerAndTheTotalIsGlobal(cur realm, t *testing.T) {
	before := Total()
	a := chart(cur, "stseqa")
	b := chart(cur, "stseqb")

	uassert.Equal(t, int64(1), publishAs(cur, a))
	uassert.Equal(t, int64(1), publishAs(cur, b), "each publisher starts at 1")
	uassert.Equal(t, int64(2), publishAs(cur, a))
	uassert.Equal(t, int64(3), publishAs(cur, a))

	uassert.Equal(t, 3, Count(a))
	uassert.Equal(t, 1, Count(b))
	uassert.Equal(t, before+4, Total(), "the global total is a delta, never an absolute")

	// Every sequence an owner was handed must be retrievable, and the other
	// owner's must not exist under the same number.
	uassert.True(t, Has(a, 3))
	uassert.False(t, Has(b, 2))
	uassert.False(t, Has(a, 4))
	uassert.False(t, Has(a, 0), "sequences start at 1; there is no statement 0")
}

func TestLatestDistinguishesNeverPublishedFromStatementZero(cur realm, t *testing.T) {
	o := chart(cur, "stlatest")

	n, ok := Latest(o)
	uassert.False(t, ok, "an address that has never published")
	uassert.Equal(t, int64(0), n)
	uassert.Equal(t, 0, Count(o))

	publishAs(cur, o)
	publishAs(cur, o)
	n, ok = Latest(o)
	uassert.True(t, ok)
	uassert.Equal(t, int64(2), n)

	// And for an address with no book at all, which must not panic.
	n, ok = Latest(addr("stlatestnone"))
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), n)
	uassert.Equal(t, 0, Count(addr("stlatestnone")))
}

// ---------------------------------------------------------------------------
// Frozen, and what Verify does and does not mean
// ---------------------------------------------------------------------------

func TestAFrozenStatementIsImmutableAcrossFurtherPosting(cur realm, t *testing.T) {
	o := chart(cur, "stfrozen")
	seq := publishAs(cur, o)
	at := PublishedAt(o, seq)

	postAs(cur, o, "1100", "4000", 9999, "a sale after the freeze")

	a, l, q, net, claims := BalanceSheet(o, seq)
	uassert.Equal(t, wantAssets, a, "the frozen figures must not move")
	uassert.Equal(t, wantLiabs, l)
	uassert.Equal(t, wantEquity, q)
	uassert.Equal(t, wantNet, net)
	uassert.Equal(t, wantClaims, claims)
	uassert.Equal(t, at, PublishedAt(o, seq))

	// And the LIVE figures did move, or the assertions above prove nothing.
	liveA, _, _, liveNet, _ := CurrentBalanceSheet(o)
	uassert.Equal(t, wantAssets+9999, liveA)
	uassert.Equal(t, wantNet+9999, liveNet)
	uassert.False(t, liveA == a, "precondition: the live chart must have moved")
}

func TestVerifyIsTrueUntilAFigureMoves(cur realm, t *testing.T) {
	o := chart(cur, "stverify")
	seq := publishAs(cur, o)
	uassert.True(t, Verify(o, seq), "nothing has happened since the freeze")

	postAs(cur, o, "1100", "4000", 1, "one unit of revenue")
	uassert.False(t, Verify(o, seq), "the net moved, so the figures no longer hold")

	// A second statement taken now verifies, and the first still does not.
	seq2 := publishAs(cur, o)
	uassert.True(t, Verify(o, seq2))
	uassert.False(t, Verify(o, seq))
}

// THE PUBLISHED CEILING, asserted as behaviour. Verify answers "do the frozen
// figures still hold?", NOT "is the chart untouched?" -- and the gap is
// demonstrable: moving an amount between two ASSET accounts leaves every
// figure and every census row identical, so Verify still reads true over a
// chart that has provably changed.
//
// A reader who quotes Verify as a seal on the chart's history is wrong, and
// this test is why that sentence is in the package doc rather than a hope.
func TestVerifyCannotSeeAChartChangeThatLeavesEveryFigureEqual(cur realm, t *testing.T) {
	o := chart(cur, "stverifyhole")
	seq := publishAs(cur, o)
	uassert.True(t, Verify(o, seq))

	cashBefore, _ := books.Balance(o, "1000")
	dBefore, cBefore := books.Totals(o)
	entriesBefore := books.EntryCount(o)

	// Debit cash, credit receivables: both are assets, so the section total is
	// unmoved and no balance crosses zero.
	postAs(cur, o, "1000", "1100", 100, "a receivable settles in cash")

	cashAfter, _ := books.Balance(o, "1000")
	dAfter, cAfter := books.Totals(o)
	uassert.Equal(t, cashBefore+100, cashAfter, "the chart DID change")
	uassert.Equal(t, dBefore+100, dAfter)
	uassert.Equal(t, cBefore+100, cAfter)
	uassert.Equal(t, entriesBefore+1, books.EntryCount(o))

	uassert.True(t, Verify(o, seq),
		"and Verify still reads true: it reconciles FIGURES, not history")

	// Every figure is genuinely unmoved, which is why Verify cannot see it.
	a, l, q, net, claims := BalanceSheet(o, seq)
	liveA, liveL, liveQ, liveNet, liveClaims := CurrentBalanceSheet(o)
	uassert.Equal(t, a, liveA)
	uassert.Equal(t, l, liveL)
	uassert.Equal(t, q, liveQ)
	uassert.Equal(t, net, liveNet)
	uassert.Equal(t, claims, liveClaims)
	uassert.Equal(t, Rows(o, seq), CurrentRows(o))
	uassert.Equal(t, AbnormalCount(o, seq), CurrentAbnormalCount(o))
}

// Verify compares the census too, not only the eight totals. A posting that
// drives one account negative without moving its section total must be caught.
func TestVerifySeesANewCensusRow(cur realm, t *testing.T) {
	o := chart(cur, "stverifycensus")
	seq := publishAs(cur, o)
	uassert.Equal(t, 0, AbnormalCount(o, seq))

	// Credit cash and debit receivables by more than cash holds: cash goes
	// negative (abnormal for an asset) while Assets as a whole is unmoved.
	postAs(cur, o, "1100", "1000", 12000, "an overdraft, as far as the book knows")

	liveA, _, _, _, _ := CurrentBalanceSheet(o)
	uassert.Equal(t, wantAssets, liveA, "the section total is unmoved")
	uassert.Equal(t, 1, CurrentAbnormalCount(o), "but one account is now abnormal")
	uassert.False(t, Verify(o, seq),
		"a census change is a difference Verify must report")
}

// ---------------------------------------------------------------------------
// Verify's four INDEPENDENT questions
// ---------------------------------------------------------------------------
//
// Verify compares eight figures and they are only FOUR independent questions
// over any chart r/books can produce. The reason is the identity this product
// states everywhere: Sum(RawDelta) == 0 forces
//
//	Assets == Liabilities + Equity + (Revenue - Expenses) == Claims
//
// so the free coordinates of a chart change are Rows, Liabilities, Equity,
// Revenue and Expenses — five — and Assets, Claims and CumulativeNet are
// determined by them. The four tests below move ONE group at a time while
// holding every other compared figure equal, which is the only form in which
// each group's comparison can be shown to carry weight.
//
// Why this matters beyond coverage: it is the measurement behind the AUDIT.md
// finding that Verify's Assets and Claims comparisons are, TOGETHER, fully
// redundant. There is no chart change this suite or any caller can produce
// that moves either without moving one of the other five, which is why there
// is no fifth test here and why tools/test_statements_r_sabotage.sh records
// that group as uncatchable rather than as a gap.

// Rows is the one figure that moves alone: an account with no postings has a
// zero balance, which is not abnormal, so it changes the row count and nothing
// else whatsoever.
func TestVerifySeesARowCountChangeAndNothingElse(cur realm, t *testing.T) {
	o := chart(cur, "stverifyrows")
	seq := publishAs(cur, o)
	uassert.True(t, Verify(o, seq))

	acctAs(cur, o, "1900", "An account that will never be posted to")

	// Every other compared figure is provably unmoved.
	a, l, q, net, claims := CurrentBalanceSheet(o)
	uassert.Equal(t, wantAssets, a)
	uassert.Equal(t, wantLiabs, l)
	uassert.Equal(t, wantEquity, q)
	uassert.Equal(t, wantNet, net)
	uassert.Equal(t, wantClaims, claims)
	r, x, _ := CurrentIncomeStatement(o)
	uassert.Equal(t, wantRevenue, r)
	uassert.Equal(t, wantExpenses, x)
	uassert.Equal(t, 0, CurrentAbnormalCount(o))
	uassert.Equal(t, wantRows+1, CurrentRows(o), "the row count is the ONLY change")

	uassert.False(t, Verify(o, seq),
		"an account opened since the freeze is a difference, even with no postings")
}

// A liability<->equity reshuffle moves Liabilities and Equity and nothing else:
// both are credit-normal, so Assets, the net and Claims are all unmoved and the
// row count is untouched. It is the ONLY shape that isolates this pair, which
// is why dropping BOTH comparisons is catchable while dropping either alone is
// not.
func TestVerifySeesALiabilityEquityReshuffle(cur realm, t *testing.T) {
	o := chart(cur, "stverifyclaims")
	seq := publishAs(cur, o)
	uassert.True(t, Verify(o, seq))

	// Debit the payable to nil and credit it to capital: the owner has
	// reclassified a 700 payable as contributed capital.
	postAs(cur, o, "2000", "3000", wantLiabs, "payable reclassified to capital")

	a, l, q, net, claims := CurrentBalanceSheet(o)
	uassert.Equal(t, int64(0), l, "liabilities moved")
	uassert.Equal(t, wantEquity+wantLiabs, q, "and equity moved by the same amount")
	uassert.Equal(t, wantAssets, a, "assets did NOT move")
	uassert.Equal(t, wantNet, net, "nor the net")
	uassert.Equal(t, wantClaims, claims, "nor claims, which is the pair's sum")
	r, x, _ := CurrentIncomeStatement(o)
	uassert.Equal(t, wantRevenue, r)
	uassert.Equal(t, wantExpenses, x)
	uassert.Equal(t, wantRows, CurrentRows(o))
	uassert.Equal(t, 0, CurrentAbnormalCount(o),
		"the payable is at zero, and zero is not abnormal")

	uassert.False(t, Verify(o, seq))
}

// A revenue<->expense reshuffle moves Revenue and Expenses and leaves the NET
// unchanged, because the net is their difference and both fall by the same
// amount. So it isolates the performance pair from everything on the balance
// sheet — and it is why CumulativeNet's own comparison adds nothing a reader
// can observe.
func TestVerifySeesARevenueExpenseReshuffle(cur realm, t *testing.T) {
	o := chart(cur, "stverifyperf")
	seq := publishAs(cur, o)
	uassert.True(t, Verify(o, seq))

	// Debit sales, credit rent: 200 of billed revenue is recognised instead as
	// a reduction of the rent accrual. Both totals fall by 200.
	const moved int64 = 200
	postAs(cur, o, "4000", "5000", moved, "sales credit applied against rent")

	r, x, net := CurrentIncomeStatement(o)
	uassert.Equal(t, wantRevenue-moved, r, "revenue moved")
	uassert.Equal(t, wantExpenses-moved, x, "expenses moved by the same amount")
	uassert.Equal(t, wantNet, net, "so the NET is unchanged — this is the point")

	a, l, q, bsNet, claims := CurrentBalanceSheet(o)
	uassert.Equal(t, wantAssets, a)
	uassert.Equal(t, wantLiabs, l)
	uassert.Equal(t, wantEquity, q)
	uassert.Equal(t, wantNet, bsNet)
	uassert.Equal(t, wantClaims, claims)
	uassert.Equal(t, wantRows, CurrentRows(o))
	uassert.Equal(t, 0, CurrentAbnormalCount(o))

	uassert.False(t, Verify(o, seq),
		"a reshuffle invisible to the bottom line is still a difference")
}

// ---------------------------------------------------------------------------
// Verify's census comparison, term by term
// ---------------------------------------------------------------------------

// The census is compared ROW BY ROW and not only by length. This moves a
// balance between two already-abnormal accounts: the census keeps its length,
// its codes and its kinds, and only a balance differs.
func TestVerifySeesACensusBalanceChangeWithEveryFigureEqual(cur realm, t *testing.T) {
	o := addr("stverifycensusbal")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1200", "Overdrawn one")
	acctAs(cur, o, "1300", "Overdrawn two")
	acctAs(cur, o, "3000", "Capital")
	postAs(cur, o, "1000", "3000", 2000, "opening")
	postAs(cur, o, "3000", "1200", 100, "drive 1200 to -100")
	postAs(cur, o, "3000", "1300", 200, "drive 1300 to -200")

	seq := publishAs(cur, o)
	uassert.Equal(t, 2, AbnormalCount(o, seq), "precondition: two census rows")
	assetsBefore, _, _, _, _ := BalanceSheet(o, seq)
	uassert.Equal(t, int64(1700), assetsBefore, "2000 - 100 - 200")
	_, _, _, _, b0 := AbnormalAt(o, seq, 0)
	_, _, _, _, b1 := AbnormalAt(o, seq, 1)
	uassert.Equal(t, int64(-100), b0)
	uassert.Equal(t, int64(-200), b1)
	uassert.True(t, Verify(o, seq))

	// Move 50 between the two overdrawn accounts. Both stay negative, so the
	// census keeps both rows, and assets as a whole is unmoved.
	postAs(cur, o, "1200", "1300", 50, "50 moved between two overdrawn accounts")

	a, l, q, net, claims := CurrentBalanceSheet(o)
	uassert.Equal(t, assetsBefore, a, "assets did not move")
	uassert.Equal(t, int64(0), l)
	uassert.Equal(t, int64(1700), q)
	uassert.Equal(t, int64(0), net)
	uassert.Equal(t, claims, a)
	uassert.Equal(t, 4, CurrentRows(o))
	uassert.Equal(t, 2, CurrentAbnormalCount(o), "and the census keeps its length")

	uassert.False(t, Verify(o, seq),
		"a census row's BALANCE moved, which only the term-by-term compare sees")
}

// The harder half: the census keeps its length, every figure, every kind AND
// every balance, and only a CODE differs. Nothing but the Code term in Verify's
// row compare can see this.
//
// The construction is exact and was derived, not guessed. Three asset accounts
// and one equity account; before the freeze 1000 is at -100 and after it 1002
// is at -100, with assets 150 throughout:
//
//	        before                  after
//	1000     -100   (census)         +150
//	1001     +100                    +100
//	1002     +150                    -100   (census)
//	3000     +150                    +150
//	assets    150                     150
//	census  [1000: -100]           [1002: -100]
//
// One posting makes the transition: debit 1000 by 250 and credit 1002 by 250.
func TestVerifySeesACensusCodeChangeWithEveryBalanceEqual(cur realm, t *testing.T) {
	o := addr("stverifycensuscode")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "First asset")
	acctAs(cur, o, "1001", "Second asset")
	acctAs(cur, o, "1002", "Third asset")
	acctAs(cur, o, "3000", "Capital")
	postAs(cur, o, "1001", "3000", 100, "capital into the second asset")
	postAs(cur, o, "1002", "3000", 50, "capital into the third asset")
	postAs(cur, o, "1002", "1000", 100, "the first asset funds the third")

	seq := publishAs(cur, o)
	assetsBefore, _, _, _, _ := BalanceSheet(o, seq)
	uassert.Equal(t, int64(150), assetsBefore)
	uassert.Equal(t, 1, AbnormalCount(o, seq), "precondition: exactly one census row")
	codeBefore, _, kindBefore, _, balBefore := AbnormalAt(o, seq, 0)
	uassert.Equal(t, "1000", codeBefore)
	uassert.Equal(t, int64(-100), balBefore)
	uassert.True(t, Verify(o, seq))

	postAs(cur, o, "1000", "1002", 250, "the overdraft moves to the third asset")

	// Republish to read the AFTER census through the same accessors, and assert
	// against the BEFORE row: same length, same kind, same balance, new code.
	seq2 := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq2), "still exactly one census row")
	codeAfter, _, kindAfter, _, balAfter := AbnormalAt(o, seq2, 0)
	uassert.Equal(t, "1002", codeAfter, "a DIFFERENT account is overdrawn")
	uassert.Equal(t, kindBefore, kindAfter, "same kind")
	uassert.Equal(t, balBefore, balAfter, "and the SAME balance")

	a, l, q, net, claims := BalanceSheet(o, seq2)
	uassert.Equal(t, assetsBefore, a, "every figure is equal to the frozen one")
	uassert.Equal(t, int64(0), l)
	uassert.Equal(t, int64(150), q)
	uassert.Equal(t, int64(0), net)
	uassert.Equal(t, assetsBefore, claims)
	uassert.Equal(t, Rows(o, seq), Rows(o, seq2))

	uassert.False(t, Verify(o, seq),
		"only the census row's CODE differs, and that is still a difference")
	uassert.True(t, Verify(o, seq2), "and the fresh statement holds")
}

func TestCurrentAccessorsAgreeWithAFreshPublication(cur realm, t *testing.T) {
	o := chart(cur, "stcurrent")
	seq := publishAs(cur, o)

	a, l, q, net, claims := BalanceSheet(o, seq)
	ca, cl, cq, cnet, cclaims := CurrentBalanceSheet(o)
	uassert.Equal(t, a, ca)
	uassert.Equal(t, l, cl)
	uassert.Equal(t, q, cq)
	uassert.Equal(t, net, cnet)
	uassert.Equal(t, claims, cclaims)

	r, x, n := IncomeStatement(o, seq)
	cr, cx, cn := CurrentIncomeStatement(o)
	uassert.Equal(t, r, cr)
	uassert.Equal(t, x, cx)
	uassert.Equal(t, n, cn)

	uassert.Equal(t, Rows(o, seq), CurrentRows(o))
	uassert.Equal(t, books.Accounts(o), CurrentRows(o),
		"this realm's row count must agree with the ledger's own")
	uassert.Equal(t, AbnormalCount(o, seq), CurrentAbnormalCount(o))
}

func TestTheLiveAccessorsRequireABook(cur realm, t *testing.T) {
	nobody := addr("stlivenobook")
	// Aborts*, not Panics*, and that is MEASURED -- see the harness note's
	// fourth bullet. The refusal is raised inside r/books and crosses a realm
	// boundary on its way out, even though the call shape in this frame is an
	// ordinary local one.
	uassert.AbortsContains(t, cur, "no book for",
		func() { CurrentRows(nobody) })
	uassert.AbortsContains(t, cur, "no book for",
		func() { CurrentBalanceSheet(nobody) })
	uassert.AbortsContains(t, cur, "no book for",
		func() { CurrentIncomeStatement(nobody) })
	uassert.AbortsContains(t, cur, "no book for",
		func() { CurrentAbnormalCount(nobody) })
}

// ---------------------------------------------------------------------------
// The cross-realm string contract
// ---------------------------------------------------------------------------

// parseKind's input is ANOTHER REALM'S String method output, which makes it a
// presentation format promoted to an API across a permanent boundary. The
// round trip is pinned over all five kinds rather than assumed, because
// nothing in r/books' type system enforces it and the bytes on both sides
// freeze at addpkg.
func TestParseKindRoundTripsEveryKindWordTheLedgerCanEmit(cur realm, t *testing.T) {
	for _, k := range []journal.Kind{
		journal.Asset, journal.Liability, journal.Equity,
		journal.Revenue, journal.Expense,
	} {
		uassert.Equal(t, int(k), int(parseKind(k.String())),
			"the round trip must hold for "+k.String())
	}

	// And it is FAIL-CLOSED on anything else. The zero Kind is reported
	// CREDIT-NORMAL by IsDebitNormal, so a silently-unparsed word would not
	// drop the row -- it would file it under claims and produce a statement
	// that balances and misstates.
	uassert.False(t, journal.Kind(0).IsDebitNormal(),
		"precondition: the zero kind still reads credit-normal, which is why "+
			"parseKind must panic rather than return it")
	for _, bad := range []string{
		"", "invalid", "Asset", "ASSET", "assets", "liabilities",
		"equity ", "cash", "0", "1",
	} {
		word := bad
		uassert.PanicsContains(t, cur, "unreadable account kind",
			func() { parseKind(word) }, "parseKind("+strconv.Quote(word)+")")
	}

	// journal.Kind.String() itself emits "invalid" outside 1..5, and that word
	// is in the refused set above. This is the pairing that matters: the one
	// string the ledger CAN emit for a broken kind is a string this realm
	// refuses.
	uassert.Equal(t, "invalid", journal.Kind(0).String())
	uassert.Equal(t, "invalid", journal.Kind(6).String())
}

// The three section words are stmt.Section's own String output, so the round
// trip is exact. Pinned rather than trusted, for the same reason as parseKind.
func TestParseSectionRoundTripsAndIsFailClosed(cur realm, t *testing.T) {
	for _, s := range []stmt.Section{
		stmt.SectionAssets, stmt.SectionClaims, stmt.SectionPerformance,
	} {
		uassert.Equal(t, int(s), int(parseSection(s.String())))
	}

	// Case and surrounding whitespace are tolerated, because these words
	// arrive as a user-typed MsgCall argument.
	uassert.Equal(t, int(stmt.SectionAssets), int(parseSection("  ASSETS ")))
	uassert.Equal(t, int(stmt.SectionClaims), int(parseSection("Claims")))

	for _, bad := range []string{"", "invalid", "asset", "claim", "income", "1"} {
		word := bad
		uassert.PanicsContains(t, cur, "unknown section",
			func() { parseSection(word) }, "parseSection("+strconv.Quote(word)+")")
	}
}

func TestSectionTotalReportsEachSectionsPresentedFigure(cur realm, t *testing.T) {
	o := chart(cur, "stsectot")
	seq := publishAs(cur, o)

	uassert.Equal(t, wantAssets, SectionTotal(o, seq, "assets"))
	uassert.Equal(t, wantClaims, SectionTotal(o, seq, "claims"))
	uassert.Equal(t, wantNet, SectionTotal(o, seq, "performance"),
		"the performance total is the BOTTOM LINE, not revenue + expenses")
	uassert.False(t, wantNet == wantRevenue+wantExpenses,
		"precondition: the two readings of performance must differ")

	uassert.PanicsContains(t, cur, "unknown section",
		func() { SectionTotal(o, seq, "balance sheet") })
}

// ---------------------------------------------------------------------------
// Unknown publications
// ---------------------------------------------------------------------------

func TestEveryFrozenAccessorRefusesAnUnknownStatement(cur realm, t *testing.T) {
	o := chart(cur, "stunknown")
	publishAs(cur, o)
	stranger := addr("stunknown2")

	const want = "no statement"
	uassert.PanicsContains(t, cur, want, func() { PublishedAt(o, 2) })
	uassert.PanicsContains(t, cur, want, func() { Rows(o, 2) })
	uassert.PanicsContains(t, cur, want, func() { BalanceSheet(o, 2) })
	uassert.PanicsContains(t, cur, want, func() { IncomeStatement(o, 2) })
	uassert.PanicsContains(t, cur, want, func() { SectionTotal(o, 2, "assets") })
	uassert.PanicsContains(t, cur, want, func() { AbnormalCount(o, 2) })
	uassert.PanicsContains(t, cur, want, func() { AbnormalIn(o, 2, "assets") })
	uassert.PanicsContains(t, cur, want, func() { AbnormalAt(o, 2, 0) })
	uassert.PanicsContains(t, cur, want, func() { Verify(o, 2) })

	// Sequence 1 exists for o and must not be reachable under another address.
	uassert.PanicsContains(t, cur, want, func() { BalanceSheet(stranger, 1) })
	uassert.PanicsContains(t, cur, want, func() { BalanceSheet(o, 0) })
	uassert.PanicsContains(t, cur, want, func() { BalanceSheet(o, -1) })
}

// ---------------------------------------------------------------------------
// The ledger pin
// ---------------------------------------------------------------------------

// BooksPath must BE the imported realm's own constant, not a second copy that
// could drift. Taking it by value is the whole point, so this asserts the
// identity rather than the literal.
func TestTheLedgerPinIsTheImportedRealmsOwnConstant(t *testing.T) {
	uassert.Equal(t, books.RealmPath, BooksPath)
	uassert.Equal(t, BooksPath, Ledger())
	uassert.True(t, strings.HasSuffix(BooksPath, "/books/v2"))
	uassert.False(t, BooksPath == RealmPath,
		"precondition: the two realms must be different paths")
}

// chartOf asks the ledger for its whole chart in ONE call, with the limit at
// that realm's own account cap, and refuses if the two reads disagree. The cap
// must therefore be read from r/books rather than guessed: a limit short of
// what a book may hold would silently truncate a chart, and a truncated chart
// yields a statement no identity here can tell from a correct one.
func TestTheChartRequestCoversEverythingTheLedgerCanHold(cur realm, t *testing.T) {
	o := chart(cur, "stcap")
	uassert.Equal(t, len(books.Codes(o, "", books.MaxAccountsPerBook)),
		books.Accounts(o),
		"one call at the ledger's cap must return every account in the book")

	accountsLeft, _ := books.Capacity(o)
	uassert.Equal(t, books.MaxAccountsPerBook-wantRows, accountsLeft,
		"precondition: the cap is the ledger's, and this chart is well below it")
	uassert.Equal(t, wantRows, CurrentRows(o))
	uassert.Equal(t, books.Accounts(o), CurrentRows(o))
}

// The test above runs well below the cap, so it cannot distinguish a correct
// limit from one that is merely larger than six. This one fills a book to
// EXACTLY books.MaxAccountsPerBook and publishes it, which is the only state in
// which an off-by-one in the single-call read is observable. It matters more
// here than a boundary test usually does: a truncated chart produces a
// statement that still BALANCES -- dropping an account removes its balance from
// one side of an identity that was only ever a restatement of
// totalDebits == totalCredits -- so no figure this realm publishes could
// reveal the loss. The books.Accounts/len(Codes) disagreement check in chartOf
// is the only thing that can, and this is the test that proves it is reached.
//
// The chart cycles leading digits 1..5 so a full-cap walk also drives every
// branch of parseKind, including the ones the six-account fixture never has
// more than one row of.
func TestAChartFilledToTheLedgersCapIsPublishedWhole(cur realm, t *testing.T) {
	o := addr("stfullcap")
	openBookAs(cur, o)

	full := books.MaxAccountsPerBook
	for i := 0; i < full; i++ {
		lead := strconv.Itoa(i%5 + 1) // "1".."5"
		acctAs(cur, o, lead+"-"+strconv.Itoa(i), "Account "+strconv.Itoa(i))
	}
	uassert.Equal(t, full, books.Accounts(o),
		"precondition: the book is filled to the ledger's own cap")
	left, _ := books.Capacity(o)
	uassert.Equal(t, 0, left, "precondition: and has no room left")

	// The enumerator returns all of them in the one call chartOf makes.
	uassert.Equal(t, full, len(books.Codes(o, "", books.MaxAccountsPerBook)))

	seq := publishAs(cur, o)
	uassert.Equal(t, full, Rows(o, seq),
		"every account at the cap must appear as a row")
	uassert.Equal(t, full, CurrentRows(o))

	// Nothing was posted, so every figure is zero and the census is empty --
	// which is what makes Rows the load-bearing assertion above. A zero
	// balance is not abnormal, so a dropped account would leave the census
	// empty too.
	a, l, q, n, c := BalanceSheet(o, seq)
	uassert.Equal(t, int64(0), a)
	uassert.Equal(t, int64(0), l)
	uassert.Equal(t, int64(0), q)
	uassert.Equal(t, int64(0), n)
	uassert.Equal(t, int64(0), c)
	uassert.Equal(t, 0, AbnormalCount(o, seq))
	uassert.True(t, Verify(o, seq))
}

// ---------------------------------------------------------------------------
// Cumulative, not periodic
// ---------------------------------------------------------------------------

// The ledger's close is a BACKDATING SEAL: it refuses entries dated at or
// before a height and sweeps no nominal account into equity. So revenue and
// expense keep accumulating across it; only a closing entry the owner posts
// moves them (v2: see statements_z_audit_2026_12_test.gno, W2C-4). Asserted
// from behaviour, because the field names claiming "cumulative" are not
// evidence that they are.
func TestTheIncomeStatementKeepsAccumulatingAcrossASeal(cur realm, t *testing.T) {
	o := chart(cur, "stclose")
	seq1 := publishAs(cur, o)
	r1, x1, n1 := IncomeStatement(o, seq1)
	_, _, q1, _, _ := BalanceSheet(o, seq1)

	h := books.Height()
	uassert.True(t, h > 0,
		"precondition: the harness height must exceed 0 for a seal below it "+
			"to leave the present postable")
	closeAs(cur, o, h-1)
	through, closed := books.ClosedThrough(o)
	uassert.True(t, closed)
	uassert.Equal(t, h-1, through)

	postAs(cur, o, "1100", "4000", 2500, "revenue after the seal")
	seq2 := publishAs(cur, o)
	r2, x2, n2 := IncomeStatement(o, seq2)
	_, _, q2, _, _ := BalanceSheet(o, seq2)

	uassert.Equal(t, r1+2500, r2, "revenue accumulates ACROSS the seal")
	uassert.Equal(t, x1, x2)
	uassert.Equal(t, n1+2500, n2)
	uassert.Equal(t, q1, q2,
		"and equity is UNMOVED: the seal sweeps nothing into retained earnings")
	uassert.Equal(t, Rows(o, seq1), Rows(o, seq2),
		"no retained-earnings account was created either")
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

func TestRenderIndexNeverNamesAPublisher(cur realm, t *testing.T) {
	o := chart(cur, "strender1")
	acctAs(cur, o, "1900", "a name that must not appear")
	publishAs(cur, o)

	out := Render("")
	uassert.True(t, strings.Contains(out, "statements published"))
	uassert.False(t, strings.Contains(out, o.String()),
		"the index must not name a publisher")
	uassert.False(t, strings.Contains(out, "a name that must not appear"),
		"the index must not carry an owner's text")
	uassert.True(t, strings.Contains(out, "claim about a claim"),
		"the loudest sentence must be on the index")
	uassert.True(t, strings.Contains(out, BooksPath),
		"the index must name the ledger it derives from")
	uassert.True(t, strings.Contains(out, "**"+strconv.Itoa(Total())+"**"))

	// "/" and whitespace are the index too, not a lookup of an empty address.
	uassert.Equal(t, out, Render("/"))
	uassert.Equal(t, out, Render("   "))
	uassert.Equal(t, out, Render("//"))
}

func TestRenderOfAMalformedPathDoesNotPanic(cur realm, t *testing.T) {
	for _, p := range []string{
		"garbage",
		"g1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
		addr("strendernone").String(),
		"!@#$%^&*()",
		"../../etc/passwd",
		strings.Repeat("z", 500),
		"0",
		"garbage/1",
		"garbage/notanumber",
		"garbage/",
		"garbage/99999999999999999999",
		"/garbage/1/2",
	} {
		path := p
		uassert.NotPanics(t, cur, func() {
			out := Render(path)
			if out == "" {
				t.Errorf("Render(%q) returned nothing", path)
			}
		}, "Render("+path+")")
	}
}

func TestRenderStatementCarriesTheFiguresAndEveryCeiling(cur realm, t *testing.T) {
	o := crossSideChart(cur, "strenderst")
	seq := publishAs(cur, o)

	out := Render(o.String() + "/" + strconv.FormatInt(seq, 10))

	uassert.True(t, strings.Contains(out, "13300"), "the assets figure")
	uassert.True(t, strings.Contains(out, "-700"), "the census balance")
	uassert.True(t, strings.Contains(out, "Accounts payable"),
		"the miscoded account's name, which is the whole finding")
	uassert.True(t, strings.Contains(out, "claim about a claim"))
	uassert.True(t, strings.Contains(out, "cumulative"),
		"the income statement must say cumulative on its face")
	uassert.True(t, strings.Contains(out, "not offered as a check"),
		"the identity's vacuity must be stated where the figures are read")
	uassert.True(t, strings.Contains(out, "finding to read, never a verdict"))
	uassert.True(t, strings.Contains(out, "Verify: true"))

	// After a posting that moves a figure, the same page says so.
	postAs(cur, o, "1100", "4000", 1, "one more")
	out = Render(o.String() + "/" + strconv.FormatInt(seq, 10))
	uassert.True(t, strings.Contains(out, "Verify: false"))
	uassert.True(t, strings.Contains(out, "normal life of a book"),
		"a false Verify must not read as an accusation")
}

func TestRenderPublisherListsTheNewestAndNamesTheWindow(cur realm, t *testing.T) {
	o := chart(cur, "strenderwin")
	uassert.True(t, strings.Contains(Render(o.String()), "No statement published"))

	n := RenderPublicationLimit + 3
	for i := 0; i < n; i++ {
		publishAs(cur, o)
	}
	uassert.Equal(t, n, Count(o))

	out := Render(o.String())
	oldestShown := n - RenderPublicationLimit + 1
	uassert.True(t, strings.Contains(out, "/"+strconv.Itoa(n)+")"),
		"the newest statement must be listed")
	uassert.True(t, strings.Contains(out, "/"+strconv.Itoa(oldestShown)+")"),
		"the oldest IN the window must be listed")
	uassert.False(t, strings.Contains(out, "/"+strconv.Itoa(oldestShown-1)+")"),
		"the one just outside the window must NOT be")
	uassert.True(t, strings.Contains(out,
		"most recent of "+strconv.Itoa(n)+" statements"),
		"and the window must be named rather than silently applied")
}

// Owner-supplied text reaches Render through a THIRD realm's state, which does
// not make it safer. The account NAME is an owner's free text in r/books and
// lands between two `|` delimiters here.
//
// v2: in v1 the CODE was free text too (kindFromCode constrains only its first
// character) and this test opened "12|x". books/v2 refuses any code byte
// outside [0-9A-Za-z._-] (its W5B-2), so the code-pipe half can no longer be
// staged; the refusal is asserted instead, and the name half is unchanged.
func TestRenderEscapesOwnerSuppliedTextInTheCensus(cur realm, t *testing.T) {
	o := addr("strenderxss")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code may contain only",
		func() { books.OpenAccount(cross(cur), "12|x", "Payable") },
		"books/v2 must refuse a pipe in a code")
	acctAs(cur, o, "1200", "Payable | **forged** | x")
	acctAs(cur, o, "3000", "Capital")
	// 2000, not 500: the second posting DEBITS capital 700, so an opening
	// credit of 500 would leave equity at -200 and put a SECOND row in the
	// census. The census would still be correct -- a credit-normal account
	// with a debit balance is abnormal by definition -- but the test's subject
	// would no longer be at index 0.
	postAs(cur, o, "1000", "3000", 2000, "opening")
	postAs(cur, o, "3000", "1200", 700, "drive it negative")

	seq := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq), "precondition: the row is in the census")
	code, name, _, _, _ := AbnormalAt(o, seq, 0)
	uassert.Equal(t, "1200", code)
	uassert.Equal(t, "Payable | **forged** | x", name)

	out := Render(o.String() + "/" + strconv.FormatInt(seq, 10))
	uassert.True(t, strings.Contains(out, "\\|"),
		"the pipe must be escaped, or the owner forges a column")
	uassert.False(t, strings.Contains(out, "| **forged** |"),
		"the raw pipe-delimited span must not survive into the table")
	uassert.False(t, strings.Contains(out, "**forged**"),
		"and the emphasis must be escaped too")
}

func TestRenderTruncatesOnARuneBoundaryBeforeEscaping(cur realm, t *testing.T) {
	o := addr("strendertrunc")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	// 60 multi-byte runes, past cell's 48-rune cut, each one 3 bytes.
	long := strings.Repeat("é", 60)
	acctAs(cur, o, "1200", long)
	acctAs(cur, o, "3000", "Capital")
	postAs(cur, o, "1000", "3000", 2000, "opening") // see the test above on 2000
	postAs(cur, o, "3000", "1200", 700, "drive it negative")

	seq := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq),
		"precondition: the long-named row is the only census row")
	out := Render(o.String() + "/" + strconv.FormatInt(seq, 10))
	uassert.True(t, strings.Contains(out, strings.Repeat("é", 48)+"…"),
		"48 runes then an ellipsis")
	uassert.False(t, strings.Contains(out, strings.Repeat("é", 49)),
		"and no 49th rune")
}

// The test above cannot distinguish truncate-then-escape from
// escape-then-truncate, and that is not a gap in it: "é" survives both
// sanitizers unchanged, so the two orders produce the same bytes over it. The
// orders differ only when the escaper CHANGES THE RUNE COUNT, which it does
// exactly when it inserts a backslash.
//
// So the fixture is 47 'a' then "|TAIL" — 52 runes, five past cell's 48-rune
// cut, with the pipe landing on rune 48.
//
//	truncate first (correct): 48 runes = 47a + "|", + "…" -> 47a + "|…"
//	                          TableCell escapes the pipe -> 47a + "\|…"
//	escape first  (wrong)   : TableCell -> 47a + "\|TAIL"  (53 runes)
//	                          48 runes  = 47a + "\",  + "…" -> 47a + "\…"
//
// The wrong order ends the cell in a BARE BACKSLASH immediately before the
// ellipsis: the escape sequence has been cut in half, and what follows the
// surviving backslash in the rendered row is the sanitizer's own chrome rather
// than the character it was escaping. The name is 52 bytes, well inside
// r/books' MaxNameLen.
func TestRenderTruncatesBeforeEscapingAndNotAfter(cur realm, t *testing.T) {
	o := addr("strenderorder")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1200", strings.Repeat("a", 47)+"|TAIL")
	acctAs(cur, o, "3000", "Capital")
	postAs(cur, o, "1000", "3000", 2000, "opening") // see above on 2000
	postAs(cur, o, "3000", "1200", 700, "drive it negative")

	seq := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq),
		"precondition: the long-named row is the only census row")

	out := Render(o.String() + "/" + strconv.FormatInt(seq, 10))
	uassert.True(t, strings.Contains(out, strings.Repeat("a", 47)+`\|…`),
		"the pipe must be escaped WHOLE: truncation runs first, so the "+
			"sanitizer sees a 48-rune string and escapes it afterwards")
	uassert.False(t, strings.Contains(out, strings.Repeat("a", 47)+`\…`),
		"a bare backslash before the ellipsis means the cell was escaped "+
			"first and the cut sliced the escape sequence in half")
}

// Render's two message paths — a statement number that does not parse, and a
// publisher with nothing published — are the only places this realm emits
// caller-supplied text OUTSIDE a table cell, so cell() does not protect them
// and each needs its own sanitize call. Both are asserted twice: that the
// message is reached at all, and that the echo in it is escaped.
func TestRenderRefusesAMalformedStatementNumberAndEscapesTheEcho(cur realm, t *testing.T) {
	o := chart(cur, "strendermalf")
	seq := publishAs(cur, o)
	uassert.Equal(t, int64(1), seq, "precondition: statement 1 exists")

	out := Render(o.String() + "/**boom**")
	uassert.True(t, strings.Contains(out, "is not a statement number"),
		"a number that does not parse gets a MESSAGE, not a statement page")
	uassert.False(t, strings.Contains(out, "Balance sheet"),
		"and certainly not a page for some other sequence number")
	uassert.False(t, strings.Contains(out, "**boom**"),
		"the echoed input is outside any table cell, so it needs its own "+
			"InlineText — cell() never sees it")
	uassert.True(t, strings.Contains(out, `\*\*boom\*\*`),
		"the emphasis must arrive escaped")
}

func TestRenderEscapesTheAddressOnThePublisherNotFoundPage(t *testing.T) {
	// "**boom**" carries no "/", so Render routes it to renderPublisher as an
	// address. Nothing was ever published under it, so this is the n == 0 page.
	out := Render("**boom**")
	uassert.True(t, strings.Contains(out, "No statement published"),
		"an address with nothing published gets the not-found message")
	uassert.False(t, strings.Contains(out, "**boom**"),
		"an address is a caller-supplied string like any other: it reaches "+
			"this message outside a table cell and needs its own escape")
	uassert.True(t, strings.Contains(out, `\*\*boom\*\*`))
}

// The census table has its own ceiling, separate from the publisher window's,
// and it needs its own fixture: every other census test in this file has one
// or two rows. 26 is the smallest number that exceeds RenderAbnormalLimit, so
// it pins the bound and the disclosure at once, and pins them where an
// off-by-one would show.
func TestRenderBoundsAndDisclosesTheCensus(cur realm, t *testing.T) {
	const rows = RenderAbnormalLimit + 1 // 26

	o := addr("strendercensus")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "3000", "Capital")
	for i := 0; i < rows; i++ {
		acctAs(cur, o, strconv.Itoa(1100+i), "Asset "+strconv.Itoa(i))
	}
	// One opening debit of 1000 to Cash, then one unit credited out of capital
	// into each of the 26 asset accounts: every one of them lands at -1, which
	// is abnormal for a debit-normal kind. Assets = 1000 - 26 = 974.
	postAs(cur, o, "1000", "3000", 1000, "opening")
	for i := 0; i < rows; i++ {
		postAs(cur, o, "3000", strconv.Itoa(1100+i), 1, "drive it negative")
	}

	seq := publishAs(cur, o)
	uassert.Equal(t, rows, AbnormalCount(o, seq),
		"precondition: every one of the 26 asset accounts is abnormal")
	a, _, _, _, _ := BalanceSheet(o, seq)
	uassert.Equal(t, int64(974), a, "precondition: 1000 less 26 units of 1")

	out := Render(o.String() + "/" + strconv.FormatInt(seq, 10))
	uassert.True(t, strings.Contains(out,
		"Showing "+strconv.Itoa(RenderAbnormalLimit)+" of "+
			strconv.Itoa(rows)+" rows"),
		"the ceiling must be named rather than silently applied")
	uassert.True(t, strings.Contains(out, "`"+strconv.Itoa(1100+rows-2)+"`"),
		"the last row INSIDE the bound must be rendered")
	uassert.False(t, strings.Contains(out, "`"+strconv.Itoa(1100+rows-1)+"`"),
		"and the first row outside it must not be")
}

// ---------------------------------------------------------------------------
// No cross-owner aggregate
// ---------------------------------------------------------------------------

// r/books refuses to enumerate books because such a total would sum every
// stranger's self-reported assertion. The same reasoning applies one level up,
// and the only global figure here is a count. This pins that the index page
// carries no figure derived from anybody's statement.
func TestTheOnlyGlobalFigureIsACount(cur realm, t *testing.T) {
	o := chart(cur, "stnoaggr")
	publishAs(cur, o)

	out := Render("")
	uassert.True(t, strings.Contains(out, "no way to enumerate publishers"))
	for _, figure := range []string{"14000", "10000", "3300"} {
		uassert.False(t, strings.Contains(out, figure),
			"the index must not carry a figure out of any statement: "+figure)
	}
}
