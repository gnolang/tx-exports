package statements

// Regression tests for what v2 changes: the W2C-4 finding of the portfolio
// audit of 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md), and the
// move from r/books to r/books/v2 (design § 6.9 of the same document).
//
// The W2C-4 test is a port of an independent reviewer's test that FAILED on
// v1's bytes (audit_w2_test.gno). That test asserted that the published income
// statement still showed the since-inception figures after a closing entry,
// which no fix can make true without changing p/statements' arithmetic, and
// the design keeps the arithmetic. Here the realm-relevant half is asserted:
// the figures are the ledger's balances, net of the close, and the page now
// says so instead of heading them "cumulative since inception".
//
// This file sorts after statements_test.gno and follows its HARNESS NOTES:
// neither realm has a delete path, so every test uses its own owner address,
// and every call that crosses is staged in the frame that makes it.

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2"
)

const (
	sz12Heading   = "## Income statement — cumulative since inception, net of any closing entries posted to the ledger\n"
	sz12V1Heading = "## Income statement — cumulative since inception\n"

	// sz12EntryCap is books/v2's MaxEntryTotal, written out rather than read
	// from that realm so this file also compiles against r/books v1, which has
	// no such constant, for the run of these tests against v1's bytes.
	sz12EntryCap = int64(1_000_000_000_000_000)
)

// closedChart is the shared six-account chart plus a retained-earnings
// account, with both nominal accounts closed into it by the owner through
// r/books' ordinary posting API. Hand-computed from `chart`'s table:
//
//	4000 Sales     D 4000 C 4000  bal    0
//	5000 Rent      D  700 C  700  bal    0
//	3100 Retained  D  700 C 4000  bal 3300   equity
//
//	Assets 14000  Liabilities 700  Equity 10000 + 3300 = 13300
//	Revenue 0  Expenses 0  Net 0  Claims 700 + 13300 + 0 = 14000  Rows 7
func closedChart(cur realm, label string) address {
	o := chart(cur, label)
	acctAs(cur, o, "3100", "Retained earnings")
	postAs(cur, o, "4000", "3100", wantRevenue, "close sales")
	postAs(cur, o, "3100", "5000", wantExpenses, "close rent")
	return o
}

// --- W2C-4: the heading says what the figures are ---

// The port. After the owner closes revenue and expense into equity, the
// published income statement reads zero. That is the ledger's balance and is
// unchanged from v1; what v2 changes is that the page no longer heads it
// "cumulative since inception", which would tell every reader that a book that
// recorded 4000 of sales has had none.
func TestAudit202612_W2C4_AClosedBookIsNotHeadedSinceInception(cur realm, t *testing.T) {
	o := closedChart(cur, "sz12-w2c4-close")
	seq := publishAs(cur, o)

	// The figures: net of the close, exactly as the ledger holds them.
	r, x, net := IncomeStatement(o, seq)
	uassert.Equal(t, int64(0), r, "revenue is net of the closing entry")
	uassert.Equal(t, int64(0), x, "and so are expenses")
	uassert.Equal(t, int64(0), net)
	a, l, q, bsNet, claims := BalanceSheet(o, seq)
	uassert.Equal(t, wantAssets, a)
	uassert.Equal(t, wantLiabs, l)
	uassert.Equal(t, wantEquity+wantNet, q, "the closed net sits in equity")
	uassert.Equal(t, int64(0), bsNet)
	uassert.Equal(t, wantClaims, claims)
	uassert.Equal(t, wantRows+1, Rows(o, seq))

	// The page: the qualified heading, and none of v1's unqualified claims.
	page := Render(o.String() + "/1")
	uassert.True(t, strings.Contains(page, sz12Heading),
		"the income statement must be headed with the closing-entry qualification")
	uassert.False(t, strings.Contains(page, sz12V1Heading),
		"v1's unqualified 'cumulative since inception' heading must be gone")
	uassert.False(t, strings.Contains(page, "first posting forever"),
		"v1 said revenue accumulates from the first posting forever")
	uassert.False(t, strings.Contains(page, "sweeps no nominal account into equity"),
		"v1's reason, true of the seal, read as though nothing could close an account")
	uassert.True(t, strings.Contains(page, "net of what was closed"),
		"the page must say what a closed figure is")
	uassert.True(t, strings.Contains(page, "into equity automatically"),
		"the balance-sheet note must not say nothing can close a nominal account")
	uassert.True(t, strings.Contains(page, "Verify: true"),
		"precondition: nothing moved after the freeze")
}

// The index carries the same claim in prose and is corrected with it.
func TestAudit202612_W2C4_TheIndexQualifiesTheCumulativeFigures(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out,
		"**cumulative since the book's first posting, net of any closing entries posted to the ledger**"),
		"the index must qualify the cumulative figures")
	uassert.False(t, strings.Contains(out, "first posting**, not period figures: nothing in this"),
		"v1's unqualified sentence must be gone")
	uassert.True(t, strings.Contains(out, "into equity automatically"))
}

// The heading does not depend on whether the book was closed: v2 does not try
// to detect a closing entry (it cannot tell one from any other posting), so
// the qualification is unconditional. Positive control for the figures too: on
// a book never closed, the income statement is the gross since-inception one,
// and closing it afterwards moves the live figures and equity, not the frozen
// statement. This passes on v1's bytes except for the heading.
func TestAudit202612_W2C4_FiguresAreTheLedgerBalancesBeforeAndAfterAClose(cur realm, t *testing.T) {
	o := chart(cur, "sz12-w2c4-before")
	seq1 := publishAs(cur, o)
	r1, x1, n1 := IncomeStatement(o, seq1)
	uassert.Equal(t, wantRevenue, r1, "never closed: the gross since-inception figure")
	uassert.Equal(t, wantExpenses, x1)
	uassert.Equal(t, wantNet, n1)
	uassert.True(t, strings.Contains(Render(o.String()+"/1"), sz12Heading),
		"the qualified heading is unconditional")

	acctAs(cur, o, "3100", "Retained earnings")
	postAs(cur, o, "4000", "3100", wantRevenue, "close sales")
	postAs(cur, o, "3100", "5000", wantExpenses, "close rent")

	cr, cx, cn := CurrentIncomeStatement(o)
	uassert.Equal(t, int64(0), cr, "the live figures are net of the close")
	uassert.Equal(t, int64(0), cx)
	uassert.Equal(t, int64(0), cn)
	_, _, q, _, _ := CurrentBalanceSheet(o)
	uassert.Equal(t, wantEquity+wantNet, q)

	r1b, _, _ := IncomeStatement(o, seq1)
	uassert.Equal(t, wantRevenue, r1b, "the frozen statement did not move")
	uassert.False(t, Verify(o, seq1), "and the close is a difference Verify reports")
}

// --- v2 reads r/books/v2 ---

// The ledger pin, by literal as well as by identity. statements_test.gno's
// TestTheLedgerPinIsTheImportedRealmsOwnConstant asserts BooksPath equals the
// TEST's books.RealmPath, which is books/v2 only because the test imports it;
// this asserts the path the realm itself names.
func TestAudit202612_V2ReadsBooksV2(t *testing.T) {
	uassert.Equal(t, "/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2", BooksPath)
	uassert.Equal(t, "/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2", Ledger())
	uassert.Equal(t, "/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/statements/v2", RealmPath)
	uassert.True(t, strings.Contains(Render(""), "/books/v2"),
		"the index must link the ledger it reads")
}

// A behaviour only books/v2 has, observed through this realm's own reads:
// books/v2 resolves the all-uppercase spelling of an address to the lowercase
// book (its W5B-3), and r/books v1 answers "no book for" it. So a live read of
// the uppercase spelling that succeeds proves the realm's chartOf reached
// books/v2, independently of which books the test file imports.
//
// It also pins what chartOf's doc says about this realm's OWN reads: they are
// keyed on the exact string, as in v1, so the frozen statement is not found
// under the uppercase spelling, and Render reports no statement for it.
func TestAudit202612_V2LiveReadsReachTheBooksV2OwnerFold(cur realm, t *testing.T) {
	o := chart(cur, "sz12-v2-fold")
	seq := publishAs(cur, o)

	up := address(strings.ToUpper(o.String()))
	uassert.True(t, up.IsValid(), "precondition: the uppercase form is a valid address")
	uassert.True(t, up != o, "precondition: it is a different address value")
	uassert.True(t, books.HasBook(up), "precondition: books/v2 folds the owner")

	uassert.Equal(t, wantRows, CurrentRows(up), "the live read reaches books/v2's fold")
	a, _, _, net, _ := CurrentBalanceSheet(up)
	uassert.Equal(t, wantAssets, a)
	uassert.Equal(t, wantNet, net)

	uassert.Equal(t, 0, Count(up), "this realm's own keys are not folded")
	uassert.False(t, Has(up, seq))
	uassert.True(t, strings.Contains(Render(up.String()+"/1"), "No statement 1"))
}

// A book opened in books/v2 publishes; a code and an amount books v1 would
// accept but books/v2 refuses never reach this realm's figures. The refusals
// are the ledger's; they are asserted here because v1's census test depended
// on the code being free text, and an entry at books/v2's cap must still
// publish.
func TestAudit202612_V2CodesAreBooksV2Codes(cur realm, t *testing.T) {
	o := addr("sz12-v2-codes")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "3000", "Capital")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code may contain only",
		func() { books.OpenAccount(cross(cur), "1000 x", "Spaced") })
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "exceeds MaxEntryTotal",
		func() { books.PostSimple(cross(cur), "1000", "3000", sz12EntryCap+1, "over") })
	postAs(cur, o, "1000", "3000", sz12EntryCap, "the largest entry books/v2 accepts")

	seq := publishAs(cur, o)
	uassert.Equal(t, 2, Rows(o, seq), "the refused code opened no account")
	a, _, q, _, _ := BalanceSheet(o, seq)
	uassert.Equal(t, sz12EntryCap, a, "the refused entry posted nothing")
	uassert.Equal(t, sz12EntryCap, q)
}

// --- the census shows a code as stored ---

// v1 escaped every census code with the table-cell sanitizer, which escapes
// '.', '_' and '-'; inside the code span the backslashes are displayed, so the
// page named "1\.a\_b\-c" for an account coded "1.a_b-c". books/v2 admits
// exactly those characters in a code, so the defect is reachable from any
// books/v2 chart that uses them.
func TestAudit202612_CensusShowsACodeAsStored(cur realm, t *testing.T) {
	o := addr("sz12-census-code")
	openBookAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "1.a_b-c", "Odd code")
	acctAs(cur, o, "3000", "Capital")
	postAs(cur, o, "1000", "3000", 2000, "opening")
	postAs(cur, o, "3000", "1.a_b-c", 700, "drive it negative")

	seq := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq), "precondition: the odd code is the census row")
	code, _, _, _, _ := AbnormalAt(o, seq, 0)
	uassert.Equal(t, "1.a_b-c", code, "the accessor was always raw")

	out := Render(o.String() + "/1")
	uassert.True(t, strings.Contains(out, "| `1.a_b-c` | Odd code |"),
		"the census must show the code as stored")
	uassert.False(t, strings.Contains(out, `1\.a`),
		"no backslash may be displayed inside the code span")
}

// The fallback, which books/v2 cannot reach because it refuses such codes: a
// code with any byte outside books/v2's set still goes through cell, so a pipe
// is escaped as v1 escaped it. v1's census test pinned that with the code
// "12|x"; it now needs a direct call.
func TestAudit202612_CodeCellFallsBackToTheSanitizer(t *testing.T) {
	uassert.Equal(t, "1.a_b-c", codeCell("1.a_b-c"))
	uassert.Equal(t, "1000", codeCell("1000"))
	uassert.Equal(t, cell("12|x"), codeCell("12|x"))
	uassert.True(t, strings.Contains(codeCell("12|x"), `12\|x`), "the pipe is escaped")
	uassert.Equal(t, cell("1 0"), codeCell("1 0"))
	uassert.Equal(t, cell("1`0"), codeCell("1`0"))
	uassert.Equal(t, cell("1é"), codeCell("1é"), "a multi-byte rune is not in the set")
	uassert.Equal(t, "", codeCell(""))
}
