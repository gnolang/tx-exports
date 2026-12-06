package books

// Independent pre-deploy review tests (TestReview_*). Each uses its own owner.

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/nt/uassert/v0"
)

// strictParse is a byte-for-byte copy of r/cashflow's parseLegs logic (no
// trim, exact D/C), returning nil on any refusal instead of panicking.
func strictParse(legs string) []journal.Posting {
	if legs == "" {
		return nil
	}
	out := []journal.Posting{}
	for _, raw := range strings.Split(legs, ",") {
		f := strings.Split(raw, ":")
		if len(f) != 3 || f[0] == "" {
			return nil
		}
		var side journal.Side
		switch f[1] {
		case "D":
			side = journal.Debit
		case "C":
			side = journal.Credit
		default:
			return nil
		}
		amount, err := strconv.ParseInt(f[2], 10, 64)
		if err != nil || amount <= 0 {
			return nil
		}
		out = append(out, journal.Posting{Account: f[0], Side: side, Amount: amount})
	}
	return out
}

// Every allowed character in leading-after-digit, trailing and max-length
// positions round-trips through PostMulti AND through cashflow's strict parser.
func TestReview_CodeCharsetRoundTripsEdgeShapes(cur realm, t *testing.T) {
	o := addr("rvcodeedge")
	openAs(cur, o)
	codes := []string{
		"1", "5", "1.", "1-", "1_", "2...............", // 16 chars
		"3---------------", "4_______________", "5aZ09._-aZ09._-x",
		"1-.", "1.-_",
	}
	for _, c := range codes {
		uassert.True(t, len(c) <= MaxCodeLen, c)
		acctAs(cur, o, c, "n")
	}
	// one entry touching all of them (11 legs <= 16)
	var sb strings.Builder
	for i, c := range codes {
		if i > 0 {
			sb.WriteString(",")
		}
		if i == 0 {
			sb.WriteString(c + ":D:" + strconv.Itoa(len(codes)-1))
		} else {
			sb.WriteString(c + ":C:1")
		}
	}
	id := multiAs(cur, o, sb.String(), "")
	legs := EntryLegs(o, id)
	uassert.Equal(t, sb.String(), legs)
	p := strictParse(legs)
	uassert.Equal(t, len(codes), len(p), "cashflow-style strict parse")
	for i, c := range codes {
		uassert.Equal(t, c, p[i].Account)
	}
	again := multiAs(cur, o, legs, "")
	uassert.Equal(t, legs, EntryLegs(o, again))
	// 17 chars refused by length, before charset
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "too long",
		func() { OpenAccount(cross(cur), "1234567890abcdefg", "") })
}

// Probe: how the code cell renders a code that uses the allowed punctuation.
func TestReview_RenderOfPunctuatedCode(cur realm, t *testing.T) {
	o := addr("rvrendercode")
	openAs(cur, o)
	acctAs(cur, o, "1000.a_b-c", "Cash")
	out := Render(o.String())
	// Review S1, fixed: the chart shows the code exactly as stored, with no
	// markdown escapes inside its code span.
	found := false
	for _, line := range strings.Split(out, "\n") {
		if strings.HasPrefix(line, "| `1000") {
			found = true
			uassert.True(t, strings.HasPrefix(line, "| `1000.a_b-c` | Cash |"), line)
			uassert.False(t, strings.Contains(line, "\\"), line)
		}
	}
	uassert.True(t, found, "chart row for 1000.a_b-c missing")
}

// Worst case for ONE account column: every one of the N entries debits the
// same account by E. The column reaches exactly N*E and nothing overflows;
// the next write is refused for the cap.
func TestReview_SingleColumnReachesNTimesE(cur realm, t *testing.T) {
	o := chart(cur, "rvcolmax")
	for i := 0; i < MaxEntriesPerBook; i++ {
		postAs(cur, o, "1000", "4000", MaxEntryTotal, "")
	}
	n := int64(MaxEntriesPerBook)
	_, _, d, c, bal := AccountInfo(o, "1000")
	uassert.Equal(t, n*MaxEntryTotal, d)
	uassert.Equal(t, int64(0), c)
	uassert.Equal(t, n*MaxEntryTotal, bal)
	uassert.True(t, IsBalanced(o))
	_, _, off := Equation(o)
	uassert.True(t, off)
	_, _, agrees := rederiveAs(cur, o)
	uassert.True(t, agrees)
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "entry cap reached",
		func() { Reverse(cross(cur), 1, "") })
}

// Worst case for Debits+Credits of ONE account (the figure the proof's factor
// 2 is for): every entry debits 1000 by E and credits it by E-1 (fold), so
// 1000's two columns sum to ~2*N*E. Still representable.
func TestReview_FoldedAccountBothColumnsNear2NE(cur realm, t *testing.T) {
	o := chart(cur, "rvfold2ne")
	e := strconv.FormatInt(MaxEntryTotal, 10)
	e1 := strconv.FormatInt(MaxEntryTotal-1, 10)
	legs := "1000:D:" + e + ",1000:C:" + e1 + ",4000:C:1"
	for i := 0; i < MaxEntriesPerBook; i++ {
		multiAs(cur, o, legs, "")
	}
	n := int64(MaxEntriesPerBook)
	_, _, d, c, _ := AccountInfo(o, "1000")
	uassert.Equal(t, n*MaxEntryTotal, d)
	uassert.Equal(t, n*(MaxEntryTotal-1), c)
	sum := d + c
	uassert.True(t, sum > 0 && sum-d == c, "d+c fits in int64")
	uassert.True(t, IsBalanced(o))
}

// CloseThrough edges besides the ones the author pinned: negative, backwards,
// and a seal at the current height blocks Reverse too in the same block.
func TestReview_CloseThroughEdges(cur realm, t *testing.T) {
	o := chart(cur, "rvcloseedge")
	id := postAs(cur, o, "1000", "4000", 5, "")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "at must be non-negative",
		func() { CloseThrough(cross(cur), -1) })
	testing.SkipHeights(5)
	h := Height()
	closeAs(cur, o, h)
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "closed period",
		func() { Reverse(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "close must move forward",
		func() { CloseThrough(cross(cur), h-1) })
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "close must move forward",
		func() { CloseThrough(cross(cur), h) })
	testing.SkipHeights(1)
	reverseAs(cur, o, id, "next block")
	uassert.True(t, IsReversed(o, id))
}

// Folding never lets an uppercase-spelled caller (impossible on chain, forced
// here) open a second book beside the lowercase one, and a write by that
// spelling lands in the canonical book.
func TestReview_UppercaseCallerCannotOpenASecondBook(cur realm, t *testing.T) {
	o := chart(cur, "rvupperwrite")
	before := Books()
	up := address(strings.ToUpper(o.String()))
	testing.SetRealm(testing.NewUserRealm(up))
	uassert.AbortsContains(t, cur, "already has a book",
		func() { OpenBook(cross(cur)) })
	uassert.Equal(t, before, Books())
	testing.SetRealm(testing.NewUserRealm(up))
	PostSimple(cross(cur), "1000", "4000", 7, "")
	b, _ := Balance(o, "1000")
	uassert.Equal(t, int64(7), b)
}
