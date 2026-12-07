package statements

// Independent pre-deploy review tests (reviewer-added; not product code).

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2"
)

func reviewReverseAs(cur realm, from address, id uint64, memo string) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return books.Reverse(cross(cur), id, memo)
}

// Package doc (statements.gno:111-112): "after closes at several heights they
// are what has accrued since the last one". False when the last close is
// partial: the figure is neither 0 (nothing posted since the last close) nor
// 1000 (what accrued between the two closes).
func TestReview_PartialLastCloseIsNotWhatAccruedSinceIt(cur realm, t *testing.T) {
	o := chart(cur, "rv-partial-close")
	acctAs(cur, o, "3100", "Retained earnings")
	postAs(cur, o, "4000", "3100", wantRevenue, "full close sales")
	postAs(cur, o, "3100", "5000", wantExpenses, "full close rent")
	postAs(cur, o, "1100", "4000", 1000, "new sale after close 1")
	postAs(cur, o, "4000", "3100", 600, "partial close 2")

	r, x, n := CurrentIncomeStatement(o)
	uassert.Equal(t, int64(400), r)
	uassert.Equal(t, int64(0), x)
	uassert.Equal(t, int64(400), n)
	uassert.NotEqual(t, int64(0), r, "not 'accrued since the last close' (nothing was posted after it)")
	uassert.NotEqual(t, int64(1000), r, "not 'accrued between the closes' either")
	// The rendered claim ("net of what was closed") does hold: 5000 - 4600.
	seq := publishAs(cur, o)
	uassert.True(t, strings.Contains(Render(o.String()+"/"+itoa64(seq)), "net of what was closed"))
}

// A closing entry that is later REVERSED is still "posted to the ledger", but
// the figures are gross again. The heading "net of any closing entries posted
// to the ledger" is then only true if the reversal is read as part of the
// netting. Documents behaviour; NOTE-level.
func TestReview_ReversedCloseLeavesGrossFiguresUnderTheNetHeading(cur realm, t *testing.T) {
	o := chart(cur, "rv-reversed-close")
	acctAs(cur, o, "3100", "Retained earnings")
	id := postAs(cur, o, "4000", "3100", wantRevenue, "close sales")
	reviewReverseAs(cur, o, id, "undo the close")
	seq := publishAs(cur, o)
	r, _, n := IncomeStatement(o, seq)
	uassert.Equal(t, wantRevenue, r, "gross again after the reversal")
	uassert.Equal(t, wantNet, n)
	page := Render(o.String() + "/" + itoa64(seq))
	uassert.True(t, strings.Contains(page, sz12Heading))
}

// Over-closing a revenue account drives it abnormal; the census reports it in
// the performance section and the code renders raw.
func TestReview_OverCloseIsACensusRow(cur realm, t *testing.T) {
	o := chart(cur, "rv-over-close")
	acctAs(cur, o, "3100", "Retained earnings")
	postAs(cur, o, "4000", "3100", wantRevenue+250, "over-close")
	seq := publishAs(cur, o)
	uassert.Equal(t, 1, AbnormalCount(o, seq))
	code, _, kind, sec, bal := AbnormalAt(o, seq, 0)
	uassert.Equal(t, "4000", code)
	uassert.Equal(t, "revenue", kind)
	uassert.Equal(t, "performance", sec)
	uassert.Equal(t, int64(-250), bal)
	r, _, _ := IncomeStatement(o, seq)
	uassert.Equal(t, int64(-250), r)
	uassert.True(t, strings.Contains(Render(o.String()+"/"+itoa64(seq)), "| `4000` | Sales | revenue | performance | -250 |"))
}

// codeCell's raw set is EXACTLY books/v2's admitted code-byte set, byte for
// byte over all 256 values: every byte codeCell passes raw is accepted by
// books/v2's OpenAccount, and every byte books/v2 refuses goes through cell.
// So the raw path covers every code books/v2 can store and the fallback is
// unreachable from books/v2.
func TestReview_CodeCellRawSetEqualsBooksV2CodeSet(cur realm, t *testing.T) {
	o := addr("rv-codeset")
	openBookAs(cur, o)
	raw := 0
	for b := 0; b < 256; b++ {
		code := "1" + string([]byte{byte(b)})
		inSet := (b >= '0' && b <= '9') || (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || b == '.' || b == '_' || b == '-'
		if inSet {
			uassert.Equal(t, code, codeCell(code))
			raw++
			testing.SetRealm(testing.NewUserRealm(o))
			books.OpenAccount(cross(cur), code, "x")
		} else {
			uassert.Equal(t, cell(code), codeCell(code))
			testing.SetRealm(testing.NewUserRealm(o))
			uassert.AbortsContains(t, cur, "account code may contain only",
				func() { books.OpenAccount(cross(cur), code, "x") })
		}
		// No raw output may carry a byte that can close the span or split a row.
		if inSet {
			uassert.False(t, strings.ContainsAny(codeCell(code), "`|\\<>&*[]!\n\r"))
		}
	}
	uassert.Equal(t, 65, raw)
	uassert.Equal(t, 65, books.Accounts(o), "books/v2 accepted exactly the raw set")
}

// The uppercase spelling: live reads answer, the publisher page says no
// statement was ever published by that (same) account. Documented; NOTE.
func TestReview_UppercasePublisherPageDeniesPublications(cur realm, t *testing.T) {
	o := chart(cur, "rv-upper-page")
	publishAs(cur, o)
	up := address(strings.ToUpper(o.String()))
	uassert.Equal(t, wantRows, CurrentRows(up))
	uassert.Equal(t, 1, Count(o))
	page := Render(up.String())
	uassert.True(t, strings.Contains(page, "No statement published by"))
	t.Logf("uppercase publisher page: %q", page)
}

// The Render error branch puts InlineText output INSIDE a code span, where
// backslash escapes display literally and an escaped backtick still closes the
// span. Unchanged from v1. Logged for inspection.
func TestReview_RenderErrorBranchCodeSpan(t *testing.T) {
	out := Render("g1x/1`**b**|x_y")
	t.Logf("error branch: %q", out)
	out2 := Render("g1_x")
	t.Logf("publisher miss: %q", out2)
	uassert.False(t, strings.Contains(out, "**b**"))
}

func itoa64(n int64) string {
	s := ""
	if n == 0 {
		return "0"
	}
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
