package books

// Regression tests for the findings of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W1D-1, W5B-2,
// W1D-2 and W5B-3. The tests named ...Port... are the independent auditors'
// own tests (audit_w1_books_test.gno and audit_w5_test.gno), which FAILED on
// v1's bytes; here each asserts the fixed behaviour. The others pin the
// boundaries of each fix, so that a fix that is off by one, or that covers
// one posting path and not another, fails.
//
// This file sorts after books_test.gno. Realm state persists across tests
// and a book can never be deleted, so, as there, every test uses its own
// owner address. Heights are always measured relative to Height().

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/nt/uassert/v0"
)

const bk12MaxInt64 = int64(9223372036854775807)

// bk12E is MaxEntryTotal as a run-time value. Arithmetic on the constant
// itself is constant-folded, so a planted MaxEntryTotal large enough to
// overflow it would stop this file compiling instead of failing the
// assertion written to catch it.
func bk12E() int64 { return MaxEntryTotal }

// ---------------------------------------------------------------------------
// W1D-1: one entry can no longer brick a book
// ---------------------------------------------------------------------------

// W1D-1, ported from audit_w1_books_test.gno
// (TestAuditW1_OnePostBricksTheBookPermanently). On v1 a PostSimple of
// MaxInt64 was accepted, after which every later entry, and the entry's own
// reversal, aborted with "int64 overflow" forever. v2 refuses the MaxInt64
// entry before journal sees it, so the book is untouched, and an entry of
// the largest permitted size still leaves the book postable and reversible.
func TestAudit202612_W1D1_PortOnePostCannotBrickTheBook(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1brick")

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(chain.Coins(nil))
	uassert.AbortsContains(t, cur, "exceeds MaxEntryTotal",
		func() { PostSimple(cross(cur), "1000", "4000", bk12MaxInt64, "typo") })
	uassert.Equal(t, 0, EntryCount(o), "the refused entry must not be recorded")
	d, c := Totals(o)
	uassert.Equal(t, int64(0), d)
	uassert.Equal(t, int64(0), c)

	// The auditor's sequence, at the largest amount v2 accepts.
	id := postAs(cur, o, "1000", "4000", MaxEntryTotal, "largest entry")
	uassert.Equal(t, 1, EntryCount(o))

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur,
		func() { PostSimple(cross(cur), "5000", "1000", 1, "later entry") },
		"a later entry must still be accepted")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur,
		func() { Reverse(cross(cur), id, "correct it") },
		"the largest entry must still be reversible")

	uassert.Equal(t, 3, EntryCount(o))
	uassert.True(t, IsReversed(o, id))
	uassert.True(t, IsBalanced(o))
	rd, rc, agrees := rederiveAs(cur, o)
	uassert.True(t, agrees)
	uassert.Equal(t, 2*bk12E()+1, rd)
	uassert.Equal(t, rd, rc)
}

// PostSimple's bound is inclusive and exact: MaxEntryTotal is accepted,
// MaxEntryTotal+1 is refused and leaves nothing behind.
func TestAudit202612_W1D1_PostSimpleBoundIsExact(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1simple")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "exceeds MaxEntryTotal",
		func() { PostSimple(cross(cur), "1000", "4000", bk12E()+1, "") })
	uassert.Equal(t, 0, EntryCount(o))

	id := postAs(cur, o, "1000", "4000", MaxEntryTotal, "")
	_, _, _, _, total := EntryInfo(o, id)
	uassert.Equal(t, MaxEntryTotal, total)
}

// PostMulti bounds every leg and the entry's debit total, and the total
// bound applies even when no single leg is over it. Each refusal leaves the
// book untouched. A total of exactly MaxEntryTotal, split across legs, is
// accepted.
func TestAudit202612_W1D1_PostMultiBoundsEveryLegAndTheTotal(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1multi")
	e := strconv.FormatInt(MaxEntryTotal, 10)
	e1 := strconv.FormatInt(bk12E()+1, 10)
	half := strconv.FormatInt(MaxEntryTotal/2, 10)
	over := strconv.FormatInt(MaxEntryTotal/2+1, 10)
	maxI := strconv.FormatInt(bk12MaxInt64, 10)

	refused := []struct {
		legs, want string
	}{
		// a debit leg above the bound, balanced by credits each within it
		{"1000:D:" + e1 + ",4000:C:" + e + ",2000:C:1", "amount exceeds MaxEntryTotal 1000000000000000 at leg 1"},
		// a credit leg above the bound, named first so the leg check fires
		// before any debit total is formed
		{"4000:C:" + e1 + ",1000:D:" + e + ",5000:D:1", "amount exceeds MaxEntryTotal 1000000000000000 at leg 1"},
		// v1's brick, through PostMulti
		{"1000:D:" + maxI + ",4000:C:" + maxI, "amount exceeds MaxEntryTotal"},
		// every leg within the bound, the debit total one over it
		{"1000:D:" + half + ",5000:D:" + over + ",4000:C:" + half + ",2000:C:" + over,
			"entry total exceeds MaxEntryTotal"},
	}
	for i, r := range refused {
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.AbortsContains(t, cur, r.want,
			func() { PostMulti(cross(cur), r.legs, "") },
			"case "+strconv.Itoa(i))
	}
	uassert.Equal(t, 0, EntryCount(o), "no refused entry may be recorded")

	other := strconv.FormatInt(MaxEntryTotal-MaxEntryTotal/2, 10)
	id := multiAs(cur, o, "1000:D:"+half+",5000:D:"+other+",4000:C:"+e, "exactly at the bound")
	_, _, legs, _, total := EntryInfo(o, id)
	uassert.Equal(t, 3, legs)
	uassert.Equal(t, MaxEntryTotal, total)
}

// The proof at MaxEntryTotal, as arithmetic: 2 * MaxEntriesPerBook *
// MaxEntryTotal must fit in an int64. The division form is the one asked of
// the constant; the multiplication is done in a form that cannot itself
// overflow, as a second statement of the same fact. MaxEntriesPerBook is
// pinned too, because the inequality is only true for the cap it was proved
// against.
func TestAudit202612_W1D1_MaxEntryTotalLeavesRoomForEveryEntry(t *testing.T) {
	uassert.Equal(t, int64(1_000_000_000_000_000), MaxEntryTotal)
	uassert.Equal(t, 4096, MaxEntriesPerBook)
	uassert.True(t, MaxEntryTotal > 0)
	uassert.True(t, MaxEntryTotal <= bk12MaxInt64/(2*int64(MaxEntriesPerBook)),
		"MaxEntryTotal must not exceed MaxInt64 / (2 * MaxEntriesPerBook)")
	// MaxEntryTotal <= MaxInt64 / (2N) implies 2N * MaxEntryTotal <= MaxInt64,
	// so this product is computed without overflow; check it agrees. It is a
	// run-time product (bk12E), so a constant that broke the bound would wrap
	// here and fail the check rather than fail to compile.
	prod := 2 * int64(MaxEntriesPerBook) * bk12E()
	uassert.True(t, prod > 0 && prod/(2*int64(MaxEntriesPerBook)) == MaxEntryTotal,
		"2 * MaxEntriesPerBook * MaxEntryTotal must not wrap")
	// The leg-count bound used by checkEntryTotal's comment.
	uassert.True(t, int64(MaxLegsPerEntry) <= bk12MaxInt64/MaxEntryTotal)
}

// The boundary the proof is about. A book is filled to MaxEntriesPerBook-1
// entries, every one of them of the largest permitted size, and the last of
// them is then reversed: the reversal is the book's 4096th and final entry,
// and it must be accepted, not refused for overflow. Afterwards the running
// totals stand at MaxEntriesPerBook * MaxEntryTotal, every invariant holds,
// and the next write is refused because the book is FULL, never because an
// accumulator overflowed.
//
// The filler entries all post to one pair of accounts, so one account column
// carries nearly the whole book: the per-account accumulators are pushed as
// hard as the book totals.
func TestAudit202612_W1D1_MaxSizeEntryReversesAtTheCap(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1cap")
	for i := 0; i < MaxEntriesPerBook-2; i++ {
		postAs(cur, o, "1000", "4000", MaxEntryTotal, "")
	}
	// The last original entry runs the other way, so its reversal adds to
	// the same columns the fillers did.
	last := postAs(cur, o, "4000", "1000", MaxEntryTotal, "the one to correct")
	uassert.Equal(t, MaxEntriesPerBook-1, EntryCount(o))

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur,
		func() { Reverse(cross(cur), last, "reversed as the final entry") },
		"a max-size entry must be reversible as the book's last entry")
	uassert.Equal(t, MaxEntriesPerBook, EntryCount(o))
	uassert.True(t, IsReversed(o, last))

	n := int64(MaxEntriesPerBook)
	d, c := Totals(o)
	uassert.Equal(t, n*MaxEntryTotal, d)
	uassert.Equal(t, n*MaxEntryTotal, c)
	_, _, debits, credits, _ := AccountInfo(o, "1000")
	uassert.Equal(t, (n-1)*MaxEntryTotal, debits, "cash debits: every filler plus the reversal")
	uassert.Equal(t, MaxEntryTotal, credits)
	uassert.True(t, IsBalanced(o))
	dn, cn, offsets := Equation(o)
	uassert.True(t, offsets, "Equation's sums must not overflow")
	uassert.Equal(t, int64(0), dn+cn)
	rd, rc, agrees := rederiveAs(cur, o)
	uassert.True(t, agrees)
	uassert.Equal(t, n*MaxEntryTotal, rd)
	uassert.Equal(t, rd, rc)

	// Full, and every refusal names the cap, not an overflow.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "entry cap reached",
		func() { PostSimple(cross(cur), "1000", "4000", MaxEntryTotal, "") })
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "entry cap reached",
		func() { Reverse(cross(cur), 1, "") })
	_, entriesLeft := Capacity(o)
	uassert.Equal(t, 0, entriesLeft)
}

// ---------------------------------------------------------------------------
// W5B-2: EntryLegs output re-posts to the accounts it names
// ---------------------------------------------------------------------------

// W5B-2, ported from audit_w5_test.gno
// (TestAuditW5_EntryLegsRepostLandsInADifferentAccount). On v1 an account
// "1000 " could be opened beside "1000", and re-posting EntryLegs output for
// an entry against "1000 " landed in "1000", because PostMulti trims each
// code. v2 refuses "1000 " at OpenAccount, and the round trip, run on the
// auditor's own shape with legal codes, lands exactly where EntryLegs says.
func TestAudit202612_W5B2_PortEntryLegsRepostLandsInTheNamedAccount(cur realm, t *testing.T) {
	o := addr("bk12w5trim")
	openAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	for _, bad := range []string{"1000 ", " 1000", "10 00", "1000\t", "1000\n"} {
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.AbortsContains(t, cur, "account code may contain only",
			func() { OpenAccount(cross(cur), bad, "Cash (spaced code)") },
			strconv.Quote(bad))
		uassert.False(t, HasAccount(o, bad))
	}
	acctAs(cur, o, "1000.b", "Cash (second drawer)")
	acctAs(cur, o, "4000", "Sales")

	id := postAs(cur, o, "1000.b", "4000", 100, "original")
	legs := EntryLegs(o, id)
	uassert.Equal(t, "1000.b:D:100,4000:C:100", legs)

	// Re-post exactly what EntryLegs returned.
	again := multiAs(cur, o, legs, "re-post of EntryLegs output")
	uassert.Equal(t, legs, EntryLegs(o, again), "the re-posted entry has the same legs")

	named, _ := Balance(o, "1000.b")
	plain, _ := Balance(o, "1000")
	uassert.Equal(t, int64(200), named, "re-posting EntryLegs hits the account it names")
	uassert.Equal(t, int64(0), plain, "an account never named is untouched")
}

// W5B-2, ported from audit_w5_test.gno
// (TestAuditW5_EntryLegsNotRepostableForCommaCode). On v1 the code "1,9" was
// accepted and usable by PostSimple, but EntryLegs output for it could never
// be re-posted. v2 refuses every character that is a separator or whitespace
// in the leg syntax, and the characters a front end might reasonably try.
func TestAudit202612_W5B2_PortSeparatorCodesAreRefused(cur realm, t *testing.T) {
	o := addr("bk12w5comma")
	openAs(cur, o)
	for _, bad := range []string{"1,9", "1:9", "1|9", "1;9", "1/9", "1*9", "1`9", "1+9", "1é9", "1\x009"} {
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.AbortsContains(t, cur, "account code may contain only",
			func() { OpenAccount(cross(cur), bad, "bad") },
			strconv.Quote(bad))
	}
	uassert.Equal(t, 0, Accounts(o), "no refused code may be opened")

	// Every character v2 allows, in one code, is accepted and round-trips.
	acctAs(cur, o, "1aZ09._-", "Every allowed character")
	acctAs(cur, o, "4000", "Sales")
	id := postAs(cur, o, "1aZ09._-", "4000", 5, "")
	legs := EntryLegs(o, id)
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.NotAborts(t, cur, func() { PostMulti(cross(cur), legs, "re-post") },
		"EntryLegs output must be re-postable")
	b, _ := Balance(o, "1aZ09._-")
	uassert.Equal(t, int64(10), b)
}

// The round trip for the shapes EntryLegs can emit beyond a two-leg entry:
// a folded multi-leg entry (one account on both sides) and a reversal. Each
// re-post produces an entry with byte-identical legs and the same total.
// The kind rule is unchanged: a code whose leading character is not 1-5 is
// still refused, before the character rule.
func TestAudit202612_W5B2_RoundTripCoversFoldsAndReversals(cur realm, t *testing.T) {
	o := addr("bk12w5fold")
	openAs(cur, o)
	acctAs(cur, o, "1000-a", "Cash")
	acctAs(cur, o, "4000_x", "Sales")
	acctAs(cur, o, "4100.y", "Services")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "must begin 1-5",
		func() { OpenAccount(cross(cur), "9000", "Not a kind") })

	fold := multiAs(cur, o, "1000-a:D:500,1000-a:C:200,4000_x:C:200,4100.y:C:100", "fold")
	rev := reverseAs(cur, o, fold, "reversal")
	for _, id := range []uint64{fold, rev} {
		legs := EntryLegs(o, id)
		again := multiAs(cur, o, legs, "")
		uassert.Equal(t, legs, EntryLegs(o, again))
		_, _, _, _, t1 := EntryInfo(o, id)
		_, _, _, _, t2 := EntryInfo(o, again)
		uassert.Equal(t, t1, t2)
	}
	// fold +300, reversal -300, re-posted fold +300, re-posted reversal -300.
	b, _ := Balance(o, "1000-a")
	uassert.Equal(t, int64(0), b)
	uassert.True(t, IsBalanced(o))
}

// ---------------------------------------------------------------------------
// W1D-2: CloseThrough cannot seal the future
// ---------------------------------------------------------------------------

// W1D-2, ported from audit_w1_books_test.gno
// (TestAuditW1_FarFutureCloseNeverHeals). On v1 CloseThrough(MaxInt64) was
// accepted and the book was unpostable for good, however far the chain
// advanced. v2 refuses it and leaves the book never-closed.
func TestAudit202612_W1D2_PortFarFutureCloseIsRefused(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1seal")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "beyond the current height",
		func() { CloseThrough(cross(cur), bk12MaxInt64) })
	_, has := ClosedThrough(o)
	uassert.False(t, has, "a refused seal must not be recorded")

	testing.SkipHeights(10_000) // the chain advances
	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(chain.Coins(nil))
	uassert.NotAborts(t, cur,
		func() { PostSimple(cross(cur), "1000", "4000", 5, "after the chain advanced") },
		"the book must be postable")
}

// The bound is exact: Height()+1 is refused, Height() is accepted. Sealing
// the current height refuses entries for the rest of the block and no
// longer. A refused seal does not count as a close, so the seal's own
// only-forward rule is judged against the real seal, not the refused one.
func TestAudit202612_W1D2_CloseBoundIsTheCurrentHeight(cur realm, t *testing.T) {
	o := chart(cur, "bk12w1sealedge")
	testing.SkipHeights(3)
	h := Height()

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "beyond the current height",
		func() { CloseThrough(cross(cur), h+1) })
	_, has := ClosedThrough(o)
	uassert.False(t, has)

	closeAs(cur, o, h)
	through, has := ClosedThrough(o)
	uassert.True(t, has)
	uassert.Equal(t, h, through)

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "closed period",
		func() { PostSimple(cross(cur), "1000", "4000", 1, "") })

	testing.SkipHeights(1)
	postAs(cur, o, "1000", "4000", 1, "the next block")
	uassert.Equal(t, 1, EntryCount(o))

	// Height() has moved on by one, so the seal may move to it, and no further.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "beyond the current height",
		func() { CloseThrough(cross(cur), h+2) })
	closeAs(cur, o, h+1)
	through, _ = ClosedThrough(o)
	uassert.Equal(t, h+1, through)
}

// ---------------------------------------------------------------------------
// W5B-3: the uppercase spelling of an owner reads the owner's book
// ---------------------------------------------------------------------------

// W5B-3, ported from audit_w5_test.gno
// (TestAuditW5_UppercaseOwnerReadsAsNoBook), and widened to every read that
// takes an owner: each must answer for the all-uppercase spelling exactly as
// it answers for the address itself. Render of the uppercase path shows the
// owner's page under the lowercase heading.
func TestAudit202612_W5B3_PortUppercaseOwnerReadsTheSameBook(cur realm, t *testing.T) {
	o := chart(cur, "bk12w5upper")
	id := postAs(cur, o, "1000", "4000", 70, "sale")
	reverseAs(cur, o, id, "undo")
	postAs(cur, o, "5000", "1000", 9, "rent")
	testing.SkipHeights(2)
	closeAs(cur, o, Height()-1)

	up := address(strings.ToUpper(o.String()))
	uassert.True(t, up.IsValid(), "precondition: the uppercase form is a valid address")
	uassert.NotEqual(t, o.String(), up.String(), "precondition: the spellings differ")

	uassert.True(t, HasBook(up), "same address, uppercase spelling, has the book")
	out := Render(up.String())
	uassert.False(t, strings.Contains(out, "No book for"), "Render must not deny an existing book: "+out)
	uassert.True(t, strings.Contains(out, "# Book of "+o.String()), "headed with the stored spelling")
	uassert.Equal(t, Render(o.String()), out, "the same page for both spellings")

	uassert.Equal(t, OpenedAt(o), OpenedAt(up))
	b1, ok1 := Balance(o, "1000")
	b2, ok2 := Balance(up, "1000")
	uassert.Equal(t, b1, b2)
	uassert.Equal(t, ok1, ok2)
	r1, _ := RawBalance(o, "1000")
	r2, _ := RawBalance(up, "1000")
	uassert.Equal(t, r1, r2)
	n1, k1, d1, c1, bal1 := AccountInfo(o, "1000")
	n2, k2, d2, c2, bal2 := AccountInfo(up, "1000")
	uassert.Equal(t, n1+k1, n2+k2)
	uassert.Equal(t, d1, d2)
	uassert.Equal(t, c1, c2)
	uassert.Equal(t, bal1, bal2)
	uassert.True(t, HasAccount(up, "1000"))
	uassert.Equal(t, Accounts(o), Accounts(up))
	uassert.Equal(t, strings.Join(Codes(o, "", 100), ","), strings.Join(Codes(up, "", 100), ","))
	uassert.Equal(t, EntryCount(o), EntryCount(up))
	a1, m1, l1, ro1, t1 := EntryInfo(o, 2)
	a2, m2, l2, ro2, t2 := EntryInfo(up, 2)
	uassert.Equal(t, a1, a2)
	uassert.Equal(t, m1, m2)
	uassert.Equal(t, l1, l2)
	uassert.Equal(t, ro1, ro2)
	uassert.Equal(t, t1, t2)
	uassert.Equal(t, EntryLegs(o, 2), EntryLegs(up, 2))
	uassert.Equal(t, IsReversed(o, id), IsReversed(up, id))
	td1, tc1 := Totals(o)
	td2, tc2 := Totals(up)
	uassert.Equal(t, td1, td2)
	uassert.Equal(t, tc1, tc2)
	uassert.Equal(t, IsBalanced(o), IsBalanced(up))
	e1, e2, e3 := Equation(o)
	f1, f2, f3 := Equation(up)
	uassert.Equal(t, e1, f1)
	uassert.Equal(t, e2, f2)
	uassert.Equal(t, e3, f3)
	ct1, h1 := ClosedThrough(o)
	ct2, h2 := ClosedThrough(up)
	uassert.Equal(t, ct1, ct2)
	uassert.Equal(t, h1, h2)
	al1, el1 := Capacity(o)
	al2, el2 := Capacity(up)
	uassert.Equal(t, al1, al2)
	uassert.Equal(t, el1, el2)
}

// Only a VALID address is folded. A mixed-case spelling is not valid bech32
// and must still read as no book, and a string that is not an address at all
// answers exactly as in v1. Folding is a lookup rule and invents no book.
func TestAudit202612_W5B3_OnlyAValidAddressIsFolded(cur realm, t *testing.T) {
	o := addr("bk12w5mixed")
	openAs(cur, o)

	s := o.String()
	mixed := address(strings.ToUpper(s[:1]) + s[1:])
	uassert.False(t, mixed.IsValid(), "precondition: a mixed-case spelling is not valid bech32")
	uassert.False(t, HasBook(mixed), "a mixed-case spelling is not folded")
	uassert.True(t, strings.Contains(Render(mixed.String()), "No book for"))
	uassert.PanicsContains(t, cur, "no book for", func() { OpenedAt(mixed) })

	junk := address("NOT-AN-ADDRESS")
	uassert.False(t, HasBook(junk))
	b, ok := Balance(junk, "1000")
	uassert.Equal(t, int64(0), b)
	uassert.False(t, ok)

	// The uppercase spelling of an address with NO book is still no book.
	stranger := address(strings.ToUpper(addr("bk12w5nobook").String()))
	uassert.True(t, stranger.IsValid())
	uassert.False(t, HasBook(stranger))
}

// ---------------------------------------------------------------------------
// Successor identity
// ---------------------------------------------------------------------------

// RealmPath names v2, and the index states the new per-entry bound beside
// the other caps.
func TestAudit202612_RealmPathAndIndexNameV2(t *testing.T) {
	uassert.Equal(t, "/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/books/v2", RealmPath)
	out := Render("")
	uassert.True(t, strings.Contains(out, "| total per entry | 1000000000000000 |"))
	uassert.True(t, strings.Contains(out, "View a book at `"+RealmPath+":<address>`"))
}
