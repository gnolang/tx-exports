package books

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/journal"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// HARNESS NOTES. Carried from the invoices, payroll and crowdfund suites —
// measured there, and the two that bite hardest here are the first and last:
//
//   - testing.SetRealm records the override per FRAME INDEX. Stage the
//     caller INLINE in this test function's own frame before the uassert
//     call, or inside a helper that stages and calls in one frame of its
//     own. Staging inside a uassert closure does not take.
//
//   - Realm globals PERSIST across tests in one run. This realm has no
//     delete path at all — a book, once opened, is permanent — so there is
//     no begin()/tidy() pair to be had and no way to reset. EVERY TEST
//     THEREFORE GETS ITS OWN OWNER ADDRESS. That is not tidiness: OpenBook
//     aborts on a second call for the same address, so two tests sharing an
//     owner would make the later one's result depend on test ordering.
//
//   - bookCount is global and monotone for the same reason, so Books() is
//     asserted in DELTA form only. An absolute assertion here would pass
//     today and break the moment a test is added above it.
//
//   - The SEND envelope is process-global: a staged envelope must be cleared
//     with SetOriginSend(nil) before the next call, or refuseCoins fires on
//     an unrelated assertion and the test reports the harness leak as the
//     guard working.
//
//   - Aborts* vs Panics* is chosen by the CALL SHAPE, not by the code under
//     test. A crossing entrypoint invoked as F(cross(cur), ...) crosses a
//     realm boundary, so its panic is an ABORT. A plain getter like
//     Balance(owner, code) takes no realm parameter and is a local call from
//     this same package, so its panic never crosses and Aborts* cannot see
//     it at all — those use Panics*. Render() is in the second class.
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
	OpenBook(cross(cur))
}

func acctAs(cur realm, from address, code, name string) {
	testing.SetRealm(testing.NewUserRealm(from))
	OpenAccount(cross(cur), code, name)
}

func postAs(cur realm, from address, debit, credit string, amount int64, memo string) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return PostSimple(cross(cur), debit, credit, amount, memo)
}

func multiAs(cur realm, from address, legs, memo string) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return PostMulti(cross(cur), legs, memo)
}

func reverseAs(cur realm, from address, id uint64, memo string) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Reverse(cross(cur), id, memo)
}

func closeAs(cur realm, from address, through int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	CloseThrough(cross(cur), through)
}

func rederiveAs(cur realm, from address) (int64, int64, bool) {
	testing.SetRealm(testing.NewUserRealm(from))
	return Rederive(cross(cur))
}

// chart opens a book with the four accounts most tests want, one per kind
// that matters: an asset, a liability, revenue and an expense.
func chart(cur realm, label string) address {
	o := addr(label)
	openAs(cur, o)
	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "2000", "Accounts payable")
	acctAs(cur, o, "4000", "Sales")
	acctAs(cur, o, "5000", "Rent")
	return o
}

// ---------------------------------------------------------------------------
// The account kind is derived from the code
// ---------------------------------------------------------------------------

// TestKindIsDerivedFromTheLeadingDigit is the realm's whole answer to
// journal obligation 7 ("no check in this package validates an account's
// kind"), so it is pinned in both directions rather than spot-checked.
func TestKindIsDerivedFromTheLeadingDigit(t *testing.T) {
	cases := []struct {
		code string
		kind string
	}{
		{"1000", "asset"},
		{"1", "asset"},
		{"1999999", "asset"},
		{"2000", "liability"},
		{"3000", "equity"},
		{"4000", "revenue"},
		{"5000", "expense"},
	}
	for _, c := range cases {
		uassert.Equal(t, c.kind, KindOf(c.code), "KindOf("+c.code+")")
	}

	// The negative half matters more: a code that does not begin 1-5 must be
	// REFUSED, not silently bucketed. "0" and "6" are the off-by-one on each
	// end of the switch and would both survive a `>= '1'` or `<= '5'` typo.
	for _, bad := range []string{"", "0", "6", "9", "9999", "abc", "x1000", " 1000", "-1"} {
		uassert.Equal(t, "invalid", KindOf(bad), "KindOf("+bad+") should be invalid")
	}
}

func TestOpenAccountRefusesACodeOutsideOneToFive(cur realm, t *testing.T) {
	o := addr("bkkind1")
	openAs(cur, o)

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code must begin 1-5",
		func() { OpenAccount(cross(cur), "9000", "Mystery") })

	// Nothing was created, which is the half a prose refusal does not prove.
	uassert.Equal(t, 0, Accounts(o))
	uassert.False(t, HasAccount(o, "9000"))
}

func TestOpenAccountEnforcesItsOwnBounds(cur realm, t *testing.T) {
	o := addr("bkbounds")
	openAs(cur, o)

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code must not be empty",
		func() { OpenAccount(cross(cur), "", "Nameless") })

	long := "1" + strings.Repeat("0", MaxCodeLen)
	uassert.Equal(t, MaxCodeLen+1, len(long))
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code too long",
		func() { OpenAccount(cross(cur), long, "Cash") })

	// The code one byte shorter must be ACCEPTED, or the bound is off by one
	// and the test above would pass against a wrong constant.
	acctAs(cur, o, long[:MaxCodeLen], "Cash")
	uassert.True(t, HasAccount(o, long[:MaxCodeLen]))

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account name too long",
		func() { OpenAccount(cross(cur), "1001", strings.Repeat("n", MaxNameLen+1)) })

	// journal owns duplication, and its error is surfaced rather than swallowed.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "already open",
		func() { OpenAccount(cross(cur), long[:MaxCodeLen], "Cash again") })

	uassert.Equal(t, 1, Accounts(o))
}

// ---------------------------------------------------------------------------
// Book lifecycle, and authorization
// ---------------------------------------------------------------------------

func TestOpenBookIsOncePerAddressAndCountsOnce(cur realm, t *testing.T) {
	before := Books()
	o := addr("bkonce")

	openAs(cur, o)
	uassert.True(t, HasBook(o))
	uassert.Equal(t, before+1, Books())
	uassert.Equal(t, Height(), OpenedAt(o))

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "already has a book",
		func() { OpenBook(cross(cur)) })

	// The refusal must not have incremented the count. bookCount is a
	// hand-maintained counter beside the tree, so this is the one assertion
	// that would catch it drifting from books.Size().
	uassert.Equal(t, before+1, Books())
}

// TestEveryWriteRequiresTheCallerToHaveABook covers all six crossing
// functions, because mustOwnBook is the single gate in front of every one of
// them and a new write that forgot to call it would be invisible to a test
// that only checked one.
func TestEveryWriteRequiresTheCallerToHaveABook(cur realm, t *testing.T) {
	o := addr("bknobook")
	uassert.False(t, HasBook(o))

	const want = "no book for this address"

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { OpenAccount(cross(cur), "1000", "Cash") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { PostSimple(cross(cur), "1000", "4000", 1, "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { PostMulti(cross(cur), "1000:D:1,4000:C:1", "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { Reverse(cross(cur), 1, "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { CloseThrough(cross(cur), 1) })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, want,
		func() { Rederive(cross(cur)) })

	uassert.False(t, HasBook(o))
}

// TestAWriterCanOnlyEverReachTheirOwnBook is the authorization test, and the
// claim it enforces is STRUCTURAL: no mutating function takes an owner
// parameter, so there is no address for a caller to forge. A test cannot
// assert the absence of a parameter, so it asserts the consequence — a
// stranger calling every write lands in the STRANGER'S book and the target's
// is untouched, byte for byte, afterwards.
func TestAWriterCanOnlyEverReachTheirOwnBook(cur realm, t *testing.T) {
	victim := chart(cur, "bkvictim")
	id := postAs(cur, victim, "1000", "4000", 700, "the only entry")

	vAcc, vEnt := Accounts(victim), EntryCount(victim)
	vD, vC := Totals(victim)
	vBal, _ := Balance(victim, "1000")

	// A stranger with a book of their own runs the full write surface.
	attacker := chart(cur, "bkattack")
	aid := postAs(cur, attacker, "1000", "4000", 999_999, "mine, not theirs")
	multiAs(cur, attacker, "5000:D:10,2000:C:10", "also mine")
	reverseAs(cur, attacker, aid, "undo mine")
	closeAs(cur, attacker, Height()-1)

	// The victim's book is exactly as it was.
	uassert.Equal(t, vAcc, Accounts(victim))
	uassert.Equal(t, vEnt, EntryCount(victim))
	d, c := Totals(victim)
	uassert.Equal(t, vD, d)
	uassert.Equal(t, vC, c)
	b, ok := Balance(victim, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, vBal, b)
	uassert.False(t, IsReversed(victim, id))
	_, closed := ClosedThrough(victim)
	uassert.False(t, closed)
	uassert.True(t, IsBalanced(victim))

	// And the attacker's own book holds all of it, so the writes were not
	// merely refused — they landed, in the only book the caller can name.
	uassert.Equal(t, 3, EntryCount(attacker))
	uassert.True(t, IsReversed(attacker, aid))
	_, attClosed := ClosedThrough(attacker)
	uassert.True(t, attClosed)
}

// ---------------------------------------------------------------------------
// This realm takes no custody, so it must REFUSE coins
// ---------------------------------------------------------------------------

// TestEveryWriteRefusesCoins is not a precaution. There is no withdrawal
// path in this realm at all, so a coin it accepted would be stranded
// permanently — refusing is the only correct behaviour, and it has to hold
// on every entrypoint rather than on the ones that looked payable.
func TestEveryWriteRefusesCoins(cur realm, t *testing.T) {
	o := chart(cur, "bkcoins")
	id := postAs(cur, o, "1000", "4000", 100, "before")
	entriesBefore := EntryCount(o)
	acctsBefore := Accounts(o)

	const want = "holds no coins and has no withdrawal path"
	send := chain.NewCoins(chain.NewCoin("ugnot", 1))

	// OpenBook, on a caller who does not have one yet.
	fresh := addr("bkcoins2")
	testing.SetRealm(testing.NewUserRealm(fresh))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want, func() { OpenBook(cross(cur)) })
	testing.SetOriginSend(nil)
	uassert.False(t, HasBook(fresh))

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want,
		func() { OpenAccount(cross(cur), "1500", "Receivable") })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want,
		func() { PostSimple(cross(cur), "1000", "4000", 1, "") })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want,
		func() { PostMulti(cross(cur), "1000:D:1,4000:C:1", "") })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want,
		func() { Reverse(cross(cur), id, "") })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want,
		func() { CloseThrough(cross(cur), Height()-1) })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(send)
	uassert.AbortsContains(t, cur, want, func() { Rederive(cross(cur)) })
	testing.SetOriginSend(nil)

	// Nothing got through. refuseCoins runs before mustOwnBook on every one
	// of these, so a leak would show here as a changed count.
	uassert.Equal(t, entriesBefore, EntryCount(o))
	uassert.Equal(t, acctsBefore, Accounts(o))
	uassert.False(t, IsReversed(o, id))
	_, closed := ClosedThrough(o)
	uassert.False(t, closed)
	uassert.True(t, IsBalanced(o))
}

// TestAZeroSendIsNotASend pins the guard's own boundary. The check is
// len(OriginSend()) > 0, not an amount comparison, so an empty envelope must
// pass through — otherwise every ordinary call would be refused and the test
// above would still be green.
func TestAZeroSendIsNotASend(cur realm, t *testing.T) {
	o := chart(cur, "bkzerosend")
	testing.SetRealm(testing.NewUserRealm(o))
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur,
		func() { PostSimple(cross(cur), "1000", "4000", 5, "no envelope") })
	uassert.Equal(t, 1, EntryCount(o))
}

// TestTheCoinGuardUsesIsUserCallAndNotIsUser pins the choice of PREDICATE,
// which every other coin test above is blind to: under
// testing.NewUserRealm both IsUserCall() and IsUser() are true, so swapping
// one for the other leaves this whole file green. Measured — that mutation
// survived the first sweep, which is why this case exists.
//
// The two diverge only in the MsgRun ephemeral, staged here explicitly via
// testing.MakeRealm with the `<domain>/e/<addr>/run` pkgPath that
// Realm.IsUserRun matches. In that context IsUserCall() is false (pkgPath is
// non-empty) while IsUser() is true.
//
// And IsUserCall is the CORRECT predicate here, for the mirror image of the
// usual reason. In a payable realm IsUser is unsafe because the ephemeral can
// consume the envelope before forwarding, so OriginSend reads non-empty while
// the realm received nothing. This realm REFUSES rather than credits, so the
// same fact inverts: under MsgRun the tx's coins went to the EPHEMERAL's
// address, not to this realm, so there is nothing here to strand and
// refusing would block a legitimate MsgRun-driven bookkeeping call for no
// benefit. IsUser would be a fail-closed availability defect, not a safety
// hole — which is exactly why it needs its own test rather than trust.
// TestIsUserCallAndIsUserGenuinelyDiverge pins the PREMISE of refuseCoins's
// choice of predicate, and is explicit that it does not pin the choice
// itself. Both halves of that are measured, not reasoned.
//
// WHAT IT COVERS. Every other coin test in this file is blind to the
// predicate: under testing.NewUserRealm, IsUserCall() and IsUser() are both
// true, so swapping one for the other leaves the whole file green. That was
// measured — the mutation survived the first sweep, and this test exists
// because of it. What is checkable locally is that the two predicates DO
// diverge, in the MsgRun ephemeral, which is the fact refuseCoins's comment
// depends on. If a future toolchain collapsed them, the choice would become
// moot and this test would say so.
//
// WHAT IT DOES NOT COVER, and why not. Staging a MsgRun ephemeral as
// cur.Previous() is not possible in this harness, by two measurements:
//
//   - testing.NewCodeRealm("gno.land/e/<addr>/run") panics "should only be
//     called for Realms" — isRealm rejects an /e/ path. And even if it did
//     not, it derives the address as PackageAddress(pkgPath), whereas
//     IsUserRun requires addr to be the address IN the path, so the realm it
//     built could not satisfy the predicate anyway.
//   - testing.MakeRealm builds exactly the right shape, but it returns a
//     uverse `realm` that SetRealm cannot take, and passing it directly is
//     refused by the preprocessor: "only `cur` or `cross(rlm)` are allowed
//     as the first argument to a crossing function".
//
// So "IsUserCall rather than IsUser" rests on the argument below and on the
// stdlib semantics asserted here, NOT on an executed call. It is a named
// open item in AUDIT.md rather than a gap this test quietly covers.
//
// THE ARGUMENT. In a payable realm IsUser is unsafe because the MsgRun
// ephemeral can consume the envelope before forwarding, so OriginSend reads
// non-empty while the realm received nothing. This realm REFUSES rather than
// credits, so the same fact inverts: under MsgRun the transaction's coins go
// to the EPHEMERAL's address, never to this realm, so there is nothing here
// to strand and refusing would block a legitimate MsgRun-driven bookkeeping
// call for no benefit. IsUser would therefore be a fail-closed AVAILABILITY
// defect here, not a safety hole — which is the whole reason this is a named
// limitation and not a blocking finding.
func TestIsUserCallAndIsUserGenuinelyDiverge(cur realm, t *testing.T) {
	user := addr("bkpreduser")
	ephemeral := "gno.land/e/" + user.String() + "/run"

	eph := testing.MakeRealm(user, ephemeral, testing.OriginRealm())
	uassert.False(t, eph.IsUserCall(), "the ephemeral is a code realm")
	uassert.True(t, eph.IsUserRun(), "and it is the MsgRun ephemeral")
	uassert.True(t, eph.IsUser(), "so IsUser is true where IsUserCall is not")

	// The other side of the divergence: for a direct user call the two
	// agree, which is exactly why the rest of this file cannot tell them
	// apart.
	direct := testing.MakeRealm(user, "", testing.OriginRealm())
	uassert.True(t, direct.IsUserCall())
	uassert.True(t, direct.IsUser())
	uassert.False(t, direct.IsUserRun())

	// And a published code realm is neither — the third caller class, which
	// refuseCoins also lets through. Coins from a realm arrive by a banker
	// send rather than in OriginSend, so no OriginSend-based guard of either
	// spelling can refuse them; that is a chain property, not a defect here.
	other := testing.MakeRealm(
		chain.PackageAddress("gno.land/r/nt/foo"), "gno.land/r/nt/foo",
		testing.OriginRealm())
	uassert.False(t, other.IsUserCall())
	uassert.False(t, other.IsUser())
	uassert.False(t, other.IsUserRun())
}

// ---------------------------------------------------------------------------
// Posting
// ---------------------------------------------------------------------------

func TestPostSimpleRecordsBothLegs(cur realm, t *testing.T) {
	o := chart(cur, "bksimple")
	at := Height()

	id := postAs(cur, o, "1000", "4000", 5_000, "invoice 17 settled")
	uassert.Equal(t, uint64(1), id)

	// Balances are in each account's NORMAL direction: cash is debit-normal
	// so +5000, sales is credit-normal so also +5000. The raw deltas have
	// opposite signs, which is what distinguishes the two getters.
	cash, ok := Balance(o, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(5_000), cash)
	sales, ok := Balance(o, "4000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(5_000), sales)

	rawCash, ok := RawBalance(o, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(5_000), rawCash)
	rawSales, ok := RawBalance(o, "4000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(-5_000), rawSales)

	d, c := Totals(o)
	uassert.Equal(t, int64(5_000), d)
	uassert.Equal(t, int64(5_000), c)
	uassert.True(t, IsBalanced(o))
	uassert.Equal(t, 1, EntryCount(o))

	eAt, memo, legs, reversalOf, total := EntryInfo(o, id)
	uassert.Equal(t, at, eAt)
	uassert.Equal(t, "invoice 17 settled", memo)
	uassert.Equal(t, 2, legs)
	uassert.Equal(t, uint64(0), reversalOf)
	uassert.Equal(t, int64(5_000), total)

	// EntryLegs round-trips into the form PostMulti accepts. That is the
	// claim its doc makes, so it is asserted literally.
	uassert.Equal(t, "1000:D:5000,4000:C:5000", EntryLegs(o, id))

	name, kind, debits, credits, balance := AccountInfo(o, "1000")
	uassert.Equal(t, "Cash", name)
	uassert.Equal(t, "asset", kind)
	uassert.Equal(t, int64(5_000), debits)
	uassert.Equal(t, int64(0), credits)
	uassert.Equal(t, int64(5_000), balance)
}

func TestPostSimpleEnforcesItsOwnArgumentRules(cur realm, t *testing.T) {
	o := chart(cur, "bksimpargs")

	// The "books: " PREFIX is load-bearing, and these two assertions were a
	// FALSE PASS without it — found by mutation, not by review. journal
	// refuses a non-positive amount too, as ErrInvalidAmount ("journal:
	// posting amount must be positive"), which this realm surfaces as
	// `"books: " + err.Error()`. That wrapped string CONTAINS the bare
	// substring "amount must be positive", so deleting PostSimple's own guard
	// outright left both assertions green: they were satisfied by the ENGINE's
	// refusal while naming the REALM's. Anchoring on "books: amount must be
	// positive" discriminates, because the engine route can only ever produce
	// "books: journal: posting amount must be positive".
	//
	// parseLegs's sibling guard needs no such repair, and the reason is worth
	// naming rather than relying on: its message carries an " at leg N"
	// position suffix the engine cannot produce, so
	// TestParseLegsNamesTheOffendingLegPosition already discriminates there —
	// but INCIDENTALLY, as a side effect of asserting the position. That is
	// luck, not design; do not read it as the bare-substring pattern being safe.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "books: amount must be positive",
		func() { PostSimple(cross(cur), "1000", "4000", 0, "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "books: amount must be positive",
		func() { PostSimple(cross(cur), "1000", "4000", -1, "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "memo too long",
		func() { PostSimple(cross(cur), "1000", "4000", 1, strings.Repeat("m", MaxMemoLen+1)) })

	// journal owns the unknown-account refusal and its error is surfaced.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "no such account",
		func() { PostSimple(cross(cur), "1000", "4321", 1, "") })

	uassert.Equal(t, 0, EntryCount(o))

	// And the memo at exactly the cap is accepted, or "too long" is off by one.
	postAs(cur, o, "1000", "4000", 1, strings.Repeat("m", MaxMemoLen))
	uassert.Equal(t, 1, EntryCount(o))
}

// TestPostSimpleRefusesOneAccountOnBothSides carries a NON-VACUITY CONTROL,
// and the control is the point: the engine underneath would ACCEPT this entry
// and fold the two legs into a net-zero no-op. The refusal is therefore doing
// real work rather than restating something journal already enforces. If the
// control ever fails, journal learned to refuse it and this test should be
// re-read, not relaxed.
func TestPostSimpleRefusesOneAccountOnBothSides(cur realm, t *testing.T) {
	o := chart(cur, "bksameacct")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "debit and credit accounts must differ",
		func() { PostSimple(cross(cur), "1000", "1000", 500, "") })
	uassert.Equal(t, 0, EntryCount(o))

	// THE CONTROL, and it has to go around the realm to be worth anything:
	// it posts the same entry straight into the ENGINE, proving journal
	// accepts it and folds it to a net-zero no-op. Both of this realm's
	// refusals — PostSimple's two-account rule and PostMulti's
	// allOneAccount — are therefore realm-ADDED, not a restatement of
	// something the engine already enforces. Going through PostMulti here
	// would only test the realm against itself.
	ctl := chart(cur, "bksamectl")
	eng, found := book(ctl)
	uassert.True(t, found)
	_, err := eng.Post(Height(), "the engine accepts this", []journal.Posting{
		{Account: "1000", Side: journal.Debit, Amount: 500},
		{Account: "1000", Side: journal.Credit, Amount: 500},
	})
	uassert.NoError(t, err, "journal must accept a same-account two-leg entry")
	uassert.Equal(t, 1, EntryCount(ctl))
	raw, ok := RawBalance(ctl, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(0), raw, "it nets to exactly zero — a no-op entry")
	d, c := Totals(ctl)
	uassert.Equal(t, int64(500), d)
	uassert.Equal(t, int64(500), c)
	uassert.True(t, IsBalanced(ctl))
}

// TestPostMultiRefusesAnAllOneAccountEntryButAcceptsAFold pins the narrow
// rule in BOTH directions. A blanket "no repeated account" would reject the
// legitimate fold below, so the negative case alone would be satisfied by the
// wrong implementation.
func TestPostMultiRefusesAnAllOneAccountEntryButAcceptsAFold(cur realm, t *testing.T) {
	o := chart(cur, "bkallone")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "can only net to zero",
		func() { PostMulti(cross(cur), "1000:D:500,1000:C:500", "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "every leg names 1000",
		func() { PostMulti(cross(cur), "1000:D:500,1000:C:300,1000:C:200", "") })
	uassert.Equal(t, 0, EntryCount(o))

	// The legitimate fold: 1000 appears on both sides, but not alone, and
	// nets +300.
	id := multiAs(cur, o, "1000:D:500,1000:C:200,4000:C:300", "split with a fold")
	uassert.Equal(t, 1, EntryCount(o))
	raw, ok := RawBalance(o, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(300), raw)
	sales, ok := Balance(o, "4000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(300), sales)

	// journal folded the two 1000 legs into the account but kept all three
	// postings on the entry — the record of what was asked for is intact.
	_, _, legs, _, total := EntryInfo(o, id)
	uassert.Equal(t, 3, legs)
	uassert.Equal(t, int64(500), total)
	uassert.True(t, IsBalanced(o))
}

func TestPostMultiParsesEverySideSpelling(cur realm, t *testing.T) {
	o := chart(cur, "bkspell")

	// Debit spellings, each paired against a plain credit.
	for i, d := range []string{"D", "d", "DR", "dr", "Debit", "DEBIT"} {
		legs := "1000:" + d + ":10,4000:C:10"
		id := multiAs(cur, o, legs, "")
		uassert.Equal(t, "1000:D:10,4000:C:10", EntryLegs(o, id),
			"debit spelling "+strconv.Itoa(i)+": "+d)
	}
	for i, c := range []string{"C", "c", "CR", "cr", "Credit", "CREDIT"} {
		legs := "1000:D:10,4000:" + c + ":10"
		id := multiAs(cur, o, legs, "")
		uassert.Equal(t, "1000:D:10,4000:C:10", EntryLegs(o, id),
			"credit spelling "+strconv.Itoa(i)+": "+c)
	}

	// Whitespace around every field is tolerated, because a caller composing
	// the string by hand in a gnoweb form will produce it.
	id := multiAs(cur, o, "  1000 : D : 40 ,  4000 : C : 40  ", "")
	uassert.Equal(t, "1000:D:40,4000:C:40", EntryLegs(o, id))
}

// TestParseLegsNamesTheOffendingLegPosition is the reason parseLegs panics
// instead of dropping a bad leg. A dropped leg produces an UNBALANCED entry,
// and journal would then report "debits are short" — which points the caller
// at the wrong thing entirely.
func TestParseLegsNamesTheOffendingLegPosition(cur realm, t *testing.T) {
	o := chart(cur, "bkparse")

	cases := []struct {
		legs string
		want string
	}{
		{"", "no legs given"},
		{"   ", "no legs given"},
		{"1000:D:10", "at least two legs"},
		{"1000:D:10,4000:C", "expected code:side:amount at leg 2"},
		{"1000:D,4000:C:10", "expected code:side:amount at leg 1"},
		{"1000:D:10:extra,4000:C:10", "expected code:side:amount at leg 1"},
		{"1000:D:10,:C:10", "empty account code at leg 2"},
		{"1000:D:10,4000:X:10", "side must be D or C at leg 2"},
		{"1000:X:10,4000:C:10", "side must be D or C at leg 1"},
		{"1000:D:10,4000:C:abc", "amount is not an integer at leg 2"},
		{"1000:D:10,4000:C:0", "amount must be positive at leg 2"},
		{"1000:D:-5,4000:C:10", "amount must be positive at leg 1"},
	}
	for _, c := range cases {
		legs := c.legs
		testing.SetRealm(testing.NewUserRealm(o))
		uassert.AbortsContains(t, cur, c.want,
			func() { PostMulti(cross(cur), legs, "") }, "legs="+legs)
	}

	// Too many legs, built from the cap so the test cannot drift from it.
	parts := make([]string, 0, MaxLegsPerEntry+1)
	for i := 0; i <= MaxLegsPerEntry; i++ {
		parts = append(parts, "1000:D:1")
	}
	over := strings.Join(parts, ",")
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "too many legs",
		func() { PostMulti(cross(cur), over, "") })

	uassert.Equal(t, 0, EntryCount(o))
}

func TestPostMultiSurfacesJournalsBalanceError(cur realm, t *testing.T) {
	o := chart(cur, "bkunbal")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "credits are short",
		func() { PostMulti(cross(cur), "1000:D:500,4000:C:300", "") })

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "debits are short",
		func() { PostMulti(cross(cur), "1000:D:300,4000:C:500", "") })

	// An entry with two debits and no credit is a different error, and the
	// caller needs to be told which: "no credit posting", not "short".
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "no credit posting",
		func() { PostMulti(cross(cur), "1000:D:300,5000:D:200", "") })

	uassert.Equal(t, 0, EntryCount(o))
	uassert.True(t, IsBalanced(o))
}

// ---------------------------------------------------------------------------
// Correction is by reversal, never by edit
// ---------------------------------------------------------------------------

func TestReverseMirrorsTheOriginalAndIsOnceOnly(cur realm, t *testing.T) {
	o := chart(cur, "bkrev")
	id := postAs(cur, o, "1000", "4000", 900, "wrong amount")
	uassert.False(t, IsReversed(o, id))

	rid := reverseAs(cur, o, id, "correcting")
	uassert.Equal(t, uint64(2), rid)
	uassert.True(t, IsReversed(o, id))

	// The mirror: the legs are the original's with each side flipped.
	uassert.Equal(t, "1000:D:900,4000:C:900", EntryLegs(o, id))
	uassert.Equal(t, "1000:C:900,4000:D:900", EntryLegs(o, rid))

	// Both accounts are back to zero, and BOTH TOTALS GREW. That is the
	// append-only property stated arithmetically: a reversal adds, it does
	// not subtract, so the record of the mistake survives.
	cash, _ := Balance(o, "1000")
	uassert.Equal(t, int64(0), cash)
	sales, _ := Balance(o, "4000")
	uassert.Equal(t, int64(0), sales)
	d, c := Totals(o)
	uassert.Equal(t, int64(1_800), d)
	uassert.Equal(t, int64(1_800), c)
	uassert.Equal(t, 2, EntryCount(o))

	// The original is untouched: still there, still its own memo and height.
	_, memo, _, reversalOf, _ := EntryInfo(o, id)
	uassert.Equal(t, "wrong amount", memo)
	uassert.Equal(t, uint64(0), reversalOf)

	_, rmemo, _, rof, _ := EntryInfo(o, rid)
	uassert.Equal(t, "correcting", rmemo)
	uassert.Equal(t, id, rof)

	// Once only.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "already been reversed",
		func() { Reverse(cross(cur), id, "again") })
	uassert.Equal(t, 2, EntryCount(o))

	// But the reversal is itself an entry and may itself be reversed once —
	// which restores the original effect.
	uassert.False(t, IsReversed(o, rid))
	rrid := reverseAs(cur, o, rid, "un-correcting")
	uassert.True(t, IsReversed(o, rid))
	cash2, _ := Balance(o, "1000")
	uassert.Equal(t, int64(900), cash2)
	uassert.Equal(t, 3, EntryCount(o))
	_, _, _, rrof, _ := EntryInfo(o, rrid)
	uassert.Equal(t, rid, rrof)

	uassert.True(t, IsBalanced(o))
	rd, rc, agrees := rederiveAs(cur, o)
	uassert.True(t, agrees)
	uassert.Equal(t, int64(2_700), rd)
	uassert.Equal(t, int64(2_700), rc)
}

func TestReverseRefusesAnUnknownEntry(cur realm, t *testing.T) {
	o := chart(cur, "bkrevunk")
	postAs(cur, o, "1000", "4000", 10, "")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "no such entry",
		func() { Reverse(cross(cur), 999, "") })

	// Entry id 0 is never issued — ids start at 1 — and ReversalOf uses 0 as
	// its "not a reversal" sentinel, so 0 must be refused like any other
	// absent id rather than matching something.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "no such entry",
		func() { Reverse(cross(cur), 0, "") })
}

// TestAnEntryIsNotReachableFromAnotherOwnersBook closes the one place an
// owner-scoped realm can still leak: entry ids are per-book and both books
// have an entry numbered 1, so a getter that resolved the id against the
// wrong book would return a plausible answer rather than an error.
func TestAnEntryIsNotReachableFromAnotherOwnersBook(cur realm, t *testing.T) {
	a := chart(cur, "bkidsa")
	b := chart(cur, "bkidsb")

	ida := postAs(cur, a, "1000", "4000", 111, "a's entry")
	idb := postAs(cur, b, "1000", "4000", 222, "b's entry")
	uassert.Equal(t, ida, idb) // both are id 1, which is the hazard

	_, memoA, _, _, totalA := EntryInfo(a, ida)
	uassert.Equal(t, "a's entry", memoA)
	uassert.Equal(t, int64(111), totalA)

	_, memoB, _, _, totalB := EntryInfo(b, idb)
	uassert.Equal(t, "b's entry", memoB)
	uassert.Equal(t, int64(222), totalB)

	// Reversing in a's book must not mark b's identically-numbered entry.
	reverseAs(cur, a, ida, "")
	uassert.True(t, IsReversed(a, ida))
	uassert.False(t, IsReversed(b, idb))
}

// ---------------------------------------------------------------------------
// Periods
// ---------------------------------------------------------------------------

func TestCloseThroughSealsAndOnlyMovesForward(cur realm, t *testing.T) {
	o := chart(cur, "bkclose")

	_, has := ClosedThrough(o)
	uassert.False(t, has, "a book starts never-closed")

	postAs(cur, o, "1000", "4000", 10, "before the seal")
	testing.SkipHeights(5)

	seal := Height() - 1
	closeAs(cur, o, seal)
	through, has := ClosedThrough(o)
	uassert.True(t, has)
	uassert.Equal(t, seal, through)

	// Posting now is still fine: the current height is past the seal.
	postAs(cur, o, "1000", "4000", 20, "after the seal")
	uassert.Equal(t, 2, EntryCount(o))

	// The seal only moves forward.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "close must move forward",
		func() { CloseThrough(cross(cur), seal) })
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "close must move forward",
		func() { CloseThrough(cross(cur), seal-1) })

	through2, _ := ClosedThrough(o)
	uassert.Equal(t, seal, through2)
}

// TestClosingThroughZeroIsNotNeverClosed is why ClosedThrough returns two
// values. A single int64 would make these two states indistinguishable, and
// a consumer comparing `through == 0` would read a sealed book as open.
func TestClosingThroughZeroIsNotNeverClosed(cur realm, t *testing.T) {
	o := chart(cur, "bkclose0")
	_, has := ClosedThrough(o)
	uassert.False(t, has)

	closeAs(cur, o, 0)
	through, has := ClosedThrough(o)
	uassert.True(t, has)
	uassert.Equal(t, int64(0), through)
}

// TestSealingThePresentMakesTheBookUnpostable proves the hazard CloseThrough's
// doc calls out, rather than leaving it as a warning. It is the one way to
// brick a book without filling it, and it is permitted because it is the
// owner's own book — so the test asserts the brick AND the recovery.
func TestSealingThePresentMakesTheBookUnpostable(cur realm, t *testing.T) {
	o := chart(cur, "bkbrick")

	closeAs(cur, o, Height())

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "closed period",
		func() { PostSimple(cross(cur), "1000", "4000", 10, "") })
	uassert.Equal(t, 0, EntryCount(o))

	// It un-bricks itself as the chain advances, which is why this is a
	// hazard and not a loss.
	testing.SkipHeights(1)
	postAs(cur, o, "1000", "4000", 10, "the chain moved on")
	uassert.Equal(t, 1, EntryCount(o))
}

// ---------------------------------------------------------------------------
// Invariants — and what they do not prove
// ---------------------------------------------------------------------------

// TestIsBalancedAndRederiveAgreeAcrossEveryEntryKind runs both invariant tiers
// over a book with every shape in it: a fold, a multi-leg split, a reversal,
// and a closed period. IsBalanced compares two accumulators; Rederive
// replays the journal. They answer different questions and both must hold.
//
// It was called ...OverAFullHistory, and the rename is the point: "full
// history" reads as "at MaxEntriesPerBook", and this test posts FIVE entries.
// What it is actually full in is KINDS — the set that can make the accumulators
// and the rederivation disagree. The CAP is not exercised here, and the gas
// cost of Rederive over a 4096-entry book is UNMEASURED (AUDIT.md open item 1).
// A test name is read far more often than a test body, so a name that oversells
// its coverage is the same defect as a comment that does.
func TestIsBalancedAndRederiveAgreeAcrossEveryEntryKind(cur realm, t *testing.T) {
	o := chart(cur, "bkinv")

	postAs(cur, o, "1000", "4000", 1_000, "sale")
	multiAs(cur, o, "1000:D:500,1000:C:200,4000:C:300", "fold")
	multiAs(cur, o, "5000:D:250,2000:C:250", "accrue rent")
	id := postAs(cur, o, "1000", "4000", 77, "mistake")
	reverseAs(cur, o, id, "fix")
	testing.SkipHeights(2)
	closeAs(cur, o, Height()-1)

	uassert.True(t, IsBalanced(o))

	d, c := Totals(o)
	rd, rc, agrees := rederiveAs(cur, o)
	uassert.True(t, agrees, "Rederive must agree with the accumulators")
	uassert.Equal(t, d, rd)
	uassert.Equal(t, c, rc)

	// And the figures are what double-entry says they should be:
	// 1000 + 500 + 250 + 77 + 77 on each side.
	uassert.Equal(t, int64(1_904), d)
	uassert.Equal(t, int64(1_904), c)

	// Normal-direction balances, by kind.
	cash, _ := Balance(o, "1000")
	uassert.Equal(t, int64(1_300), cash) // 1000 +500 -200
	sales, _ := Balance(o, "4000")
	uassert.Equal(t, int64(1_300), sales)
	rent, _ := Balance(o, "5000")
	uassert.Equal(t, int64(250), rent) // expense: debit-normal
	payable, _ := Balance(o, "2000")
	uassert.Equal(t, int64(250), payable) // liability: credit-normal

	// The raw deltas carry the opposite sign for the two credit-normal
	// accounts, which is the whole difference between the two getters.
	rawSales, _ := RawBalance(o, "4000")
	uassert.Equal(t, int64(-1_300), rawSales)
	rawPayable, _ := RawBalance(o, "2000")
	uassert.Equal(t, int64(-250), rawPayable)
}

// TestRederiveIsOwnerScopedWithNoOwnerParameter pins the design decision in
// its doc: Rederive is a CROSSING function, not a free getter, so the owner
// pays for an O(all postings ever) walk of their own book. Exposing it as a
// read would let anyone make a stranger's book expensive to query.
func TestRederiveIsOwnerScopedWithNoOwnerParameter(cur realm, t *testing.T) {
	a := chart(cur, "bkreda")
	b := chart(cur, "bkredb")
	postAs(cur, a, "1000", "4000", 400, "")
	postAs(cur, b, "1000", "4000", 11, "")

	da, ca, agreesA := rederiveAs(cur, a)
	uassert.True(t, agreesA)
	uassert.Equal(t, int64(400), da)
	uassert.Equal(t, int64(400), ca)

	db, cb, agreesB := rederiveAs(cur, b)
	uassert.True(t, agreesB)
	uassert.Equal(t, int64(11), db)
	uassert.Equal(t, int64(11), cb)

	// An empty book rederives to zero and AGREES — "agrees" is not a
	// by-product of having entries.
	empty := addr("bkredempty")
	openAs(cur, empty)
	de, ce, agreesE := rederiveAs(cur, empty)
	uassert.True(t, agreesE)
	uassert.Equal(t, int64(0), de)
	uassert.Equal(t, int64(0), ce)
	uassert.True(t, IsBalanced(empty))
}

// ---------------------------------------------------------------------------
// Capacity
// ---------------------------------------------------------------------------

func TestCapacityCountsDownFromTheDeclaredCaps(cur realm, t *testing.T) {
	o := addr("bkcap")
	openAs(cur, o)

	a, e := Capacity(o)
	uassert.Equal(t, MaxAccountsPerBook, a)
	uassert.Equal(t, MaxEntriesPerBook, e)

	acctAs(cur, o, "1000", "Cash")
	acctAs(cur, o, "4000", "Sales")
	postAs(cur, o, "1000", "4000", 1, "")

	a, e = Capacity(o)
	uassert.Equal(t, MaxAccountsPerBook-2, a)
	uassert.Equal(t, MaxEntriesPerBook-1, e)

	// The realm's caps must be at or below the engine's, or the engine's
	// refusal would surface instead of the realm's and the numbers a caller
	// reads from Capacity would be unreachable.
	uassert.True(t, MaxLegsPerEntry <= 16, "legs cap within journal's")
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// TestRenderIndexNeverEnumeratesBooks enforces a POLICY, not a format. The
// index reports a count because an aggregate across books would be the sum
// of every stranger's self-reported assertion — so no owner address may
// appear on it.
func TestRenderIndexNeverEnumeratesBooks(cur realm, t *testing.T) {
	o := chart(cur, "bkrender1")
	postAs(cur, o, "1000", "4000", 1, "a memo that must not appear")

	out := Render("")
	uassert.True(t, strings.Contains(out, "books opened"))
	uassert.False(t, strings.Contains(out, o.String()),
		"the index must not name an owner")
	uassert.False(t, strings.Contains(out, "a memo that must not appear"),
		"the index must not carry an owner's text")
	uassert.True(t, strings.Contains(out, "no custody"))

	// The count is rendered from bookCount, so it must track it.
	uassert.True(t, strings.Contains(out, "**"+strconv.Itoa(Books())+"**"))

	// "/" and whitespace are the index too, not a lookup of an empty address.
	uassert.Equal(t, out, Render("/"))
	uassert.Equal(t, out, Render("   "))
	uassert.Equal(t, out, Render("//"))
}

// TestRenderOfAnUnopenedOrMalformedPathDoesNotPanic covers the conversion
// `address(p)` of an ARBITRARY path segment. Render is reachable by anyone
// with a URL, so a panic here is a trivially-triggerable failure on a page
// rather than a refused transaction — and address() does not validate.
func TestRenderOfAnUnopenedOrMalformedPathDoesNotPanic(cur realm, t *testing.T) {
	for _, p := range []string{
		"garbage",
		"g1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
		addr("bknosuchbook").String(),
		"!@#$%^&*()",
		"../../etc/passwd",
		strings.Repeat("z", 500),
		"0",
	} {
		path := p
		uassert.NotPanics(t, cur, func() {
			out := Render(path)
			if !strings.Contains(out, "No book for") {
				t.Errorf("Render(%q) should report no book, got: %s", path, out)
			}
		}, "Render("+path+")")
	}
}

// TestRenderBookShowsTheNewestEntriesAndNamesTheWindow is the paging
// arithmetic, and it is tested at 2*limit+ rather than at a comfortable size
// because `from := uint64(total-shown) + 1` is the kind of expression that is
// correct at every size or wrong at every size except one.
func TestRenderBookShowsTheNewestEntriesAndNamesTheWindow(cur realm, t *testing.T) {
	o := chart(cur, "bkpage")
	n := RenderEntryLimit + 5
	for i := 1; i <= n; i++ {
		postAs(cur, o, "1000", "4000", int64(i), "entry "+strconv.Itoa(i))
	}
	uassert.Equal(t, n, EntryCount(o))

	out := Render(o.String())

	// The window is the newest RenderEntryLimit entries: ids
	// n-limit+1 .. n inclusive.
	oldestShown := n - RenderEntryLimit + 1
	uassert.True(t, strings.Contains(out, "entry "+strconv.Itoa(n)),
		"the newest entry must be shown")
	uassert.True(t, strings.Contains(out, "entry "+strconv.Itoa(oldestShown)),
		"the oldest entry IN the window must be shown")
	uassert.False(t, strings.Contains(out, "entry "+strconv.Itoa(oldestShown-1)),
		"the entry just outside the window must NOT be shown")
	uassert.False(t, strings.Contains(out, "entry 1|"),
		"the first entry is far outside the window")

	// Newest first: the newest entry's memo appears BEFORE the oldest shown.
	iNew := strings.Index(out, "entry "+strconv.Itoa(n))
	iOld := strings.Index(out, "entry "+strconv.Itoa(oldestShown))
	uassert.True(t, iNew >= 0 && iOld >= 0)
	uassert.True(t, iNew < iOld, "entries must render newest first")

	// The truncation is DISCLOSED. A bounded render that does not say it is
	// bounded reads as the whole journal.
	uassert.True(t, strings.Contains(out,
		"Showing the "+strconv.Itoa(RenderEntryLimit)+" most recent of "+
			strconv.Itoa(n)+" entries"), "the window must be named")

	// Exactly RenderEntryLimit rows, counted from the table's own leading
	// "| " ids rather than from the loop that wrote them.
	rows := 0
	for i := 1; i <= n; i++ {
		if strings.Contains(out, "| entry "+strconv.Itoa(i)+" |") {
			rows++
		}
	}
	uassert.Equal(t, RenderEntryLimit, rows)

	// The header and the invariant are there, with the ceiling beside it.
	uassert.True(t, strings.Contains(out, "IsBalanced: true"))
	uassert.True(t, strings.Contains(out, "says nothing about whether the"))
	uassert.True(t, strings.Contains(out, "Chart of accounts"))
}

// TestRenderBookAtExactlyTheLimitOmitsTheWindowNote pins the boundary from
// both sides. At exactly the limit nothing is hidden, so claiming a window
// would be a false disclosure; one past it, the note must appear.
func TestRenderBookAtExactlyTheLimitOmitsTheWindowNote(cur realm, t *testing.T) {
	o := chart(cur, "bkpagelim")
	for i := 1; i <= RenderEntryLimit; i++ {
		postAs(cur, o, "1000", "4000", 1, "e"+strconv.Itoa(i))
	}
	out := Render(o.String())
	uassert.False(t, strings.Contains(out, "most recent of"),
		"at exactly the limit nothing is hidden")
	uassert.True(t, strings.Contains(out, "| e1 |"),
		"the first entry is inside the window")
	uassert.True(t, strings.Contains(out, "| e"+strconv.Itoa(RenderEntryLimit)+" |"))

	// One more entry, and the oldest falls out and the note appears.
	postAs(cur, o, "1000", "4000", 1, "overflow")
	out2 := Render(o.String())
	uassert.True(t, strings.Contains(out2, "most recent of "+
		strconv.Itoa(RenderEntryLimit+1)+" entries"))
	uassert.False(t, strings.Contains(out2, "| e1 |"),
		"the oldest entry must have fallen out of the window")
	uassert.True(t, strings.Contains(out2, "| overflow |"))
}

func TestRenderBookOfAnEmptyBookSaysSo(cur realm, t *testing.T) {
	o := addr("bkrenderempty")
	openAs(cur, o)

	out := Render(o.String())
	uassert.True(t, strings.Contains(out, "No accounts yet"))
	uassert.True(t, strings.Contains(out, "No entries yet"))
	uassert.True(t, strings.Contains(out, "never closed"))
	uassert.True(t, strings.Contains(out, "IsBalanced: true"),
		"an empty book is balanced")

	// With accounts but no entries, the chart renders and the journal does not.
	acctAs(cur, o, "1000", "Cash")
	out2 := Render(o.String())
	uassert.False(t, strings.Contains(out2, "No accounts yet"))
	uassert.True(t, strings.Contains(out2, "| `1000` | Cash | asset |"))
	uassert.True(t, strings.Contains(out2, "No entries yet"))
}

// TestRenderSanitizesEveryCallerSuppliedString is the one injection-shaped
// surface a realm with no custody still has. Account names and entry memos
// are free text from a caller and land in a markdown table, where an
// unescaped pipe ALONE is enough to forge a column.
func TestRenderSanitizesEveryCallerSuppliedString(cur realm, t *testing.T) {
	o := addr("bksanitize")
	openAs(cur, o)
	acctAs(cur, o, "1000", "Cash | **forged** | x")
	acctAs(cur, o, "4000", "Sales")
	postAs(cur, o, "1000", "4000", 1, "memo | <b>bold</b> | [x](http://e.vil)")

	out := Render(o.String())

	// THIS TEST WAS A FALSE PASS and the way it passed is the lesson. It used
	// to assert only the NEGATIVE — that "Cash | **forged** | x" does not
	// appear — and it passed while the realm still used InlineText, which does
	// not escape `|`. The real output was `Cash | \*\*forged\*\* | x`, which
	// differs from the probe string ONLY IN THE ASTERISKS: the assertion was
	// satisfied by the escaping of `*` while the pipes it NAMED went through
	// untouched. A negative assertion over a multi-character probe cannot say
	// WHICH character saved it.
	//
	// So assert the ESCAPED form POSITIVELY. This is false under InlineText and
	// true under TableCell, which is the whole discrimination.
	uassert.True(t, strings.Contains(out, "Cash \\| "),
		"the pipe in an account name must arrive ESCAPED, not merely absent-as-raw")
	uassert.True(t, strings.Contains(out, "memo \\| "),
		"the pipe in a memo must arrive ESCAPED")

	// The negatives are kept, but demoted to what they actually prove: that
	// the `<`, `>`, `[`, `(` family is escaped too. They are no longer carrying
	// the pipe claim.
	uassert.False(t, strings.Contains(out, "<b>bold</b>"))
	uassert.False(t, strings.Contains(out, "[x](http://e.vil)"))

	// The text is still THERE — sanitizing must not silently delete an
	// owner's own record of what they wrote.
	uassert.True(t, strings.Contains(out, "Cash"))
	uassert.True(t, strings.Contains(out, "bold"))

	// And the STRUCTURAL invariant, which is the one a future edit cannot
	// sidestep: in a GFM table every row must carry exactly as many UNESCAPED
	// pipes as its header. Counting rows instead — the old check — is blind to
	// a forged column, because a forgery widens a row without adding one. The
	// old count also keyed on "| `", the code column's backtick prefix, so a
	// forgery injected through the NAME field could never have moved it.
	for _, tbl := range []string{"## Chart of accounts", "## Journal"} {
		rows := tableRows(out, tbl)
		uassert.True(t, len(rows) >= 3, "table "+tbl+" should have a header, a rule and a row")
		want := unescapedPipes(rows[0])
		for i, r := range rows {
			uassert.Equal(t, want, unescapedPipes(r),
				tbl+" row "+strconv.Itoa(i)+" has a different column count than its header: "+r)
		}
	}
}

// TestCellTruncatesBeforeEscapingAtTheRuneBoundary pins the ORDERING claim
// cell()'s comment makes, because a comment asserting a hazard is handled with
// no test exercising it is the overclaim class this project treats as a defect.
//
// The name is built so the two orderings DISAGREE. A pipe sits at rune index
// 47, one before the 48-rune cut:
//
//	truncate-then-escape (correct): "a"*47 + "|"  cut, + "…", then escaped
//	                             -> "a"*47 + `\|` + "…"      pipe escaped
//	escape-then-truncate (wrong):   "a"*47 + `\|` + "b"*10, cut at 48 runes
//	                             -> "a"*47 + `\`  + "…"      BARE BACKSLASH,
//	                                which escapes the ellipsis and loses the
//	                                delimiter's escape entirely.
//
// Measured on onyx-1 with chain_id_bound: true, TableCell("aaa|bbb…") is
// `aaa\|bbb…` — plain runes and the ellipsis pass through untouched — so the
// only character the two orderings differ on is the one this test names.
func TestCellTruncatesBeforeEscapingAtTheRuneBoundary(cur realm, t *testing.T) {
	o := addr("bkcelltrunc")
	openAs(cur, o)
	acctAs(cur, o, "1000", strings.Repeat("a", 47)+"|"+strings.Repeat("b", 10))
	out := Render(o.String())

	uassert.True(t, strings.Contains(out, "\\|…"),
		"the cut must land before the pipe's escape, leaving `\\|` then the ellipsis")
	uassert.False(t, strings.Contains(out, "\\…"),
		"a backslash directly before the ellipsis means `\\|` was sliced in half")

	// And the column count still holds, which is the consequence that matters:
	// a halved escape turns the pipe back into a delimiter.
	rows := tableRows(out, "## Chart of accounts")
	uassert.True(t, len(rows) >= 3, "header, rule and one account row")
	for i, r := range rows {
		uassert.Equal(t, unescapedPipes(rows[0]), unescapedPipes(r),
			"chart row "+strconv.Itoa(i)+" column count: "+r)
	}
}

// unescapedPipes counts the `|` characters that GFM will treat as column
// delimiters — that is, those not preceded by a backslash. It is deliberately
// a byte scan and not strings.Count: strings.Count("a \\| b", "|") is 1 and
// tells you nothing about whether that pipe delimits a column.
func unescapedPipes(s string) int {
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '|' && (i == 0 || s[i-1] != '\\') {
			n++
		}
	}
	return n
}

// tableRows returns the pipe-delimited lines of the markdown table that follows
// the given heading, header and alignment rule included. It stops at the first
// line that is not part of a table so a later section cannot leak in.
func tableRows(out, heading string) []string {
	i := strings.Index(out, heading)
	if i < 0 {
		return nil
	}
	var rows []string
	started := false
	for _, ln := range strings.Split(out[i+len(heading):], "\n") {
		ln = strings.TrimSpace(ln)
		if strings.HasPrefix(ln, "|") {
			started, rows = true, append(rows, ln)
			continue
		}
		if started {
			break
		}
	}
	return rows
}

// TestRenderOfAnEmptyMemoIsMarkedRatherThanBlank covers the one formatting
// branch in the journal table. A blank cell is indistinguishable from a
// rendering bug; "_none_" says the memo was omitted on purpose.
func TestRenderOfAnEmptyMemoIsMarkedRatherThanBlank(cur realm, t *testing.T) {
	o := chart(cur, "bknomemo")
	postAs(cur, o, "1000", "4000", 1, "")
	out := Render(o.String())
	uassert.True(t, strings.Contains(out, "_none_"))
}

// TestRenderNotesReversalsInBothDirections covers the two-branch note column:
// an entry that IS a reversal, and an entry that HAS BEEN reversed. They are
// different facts about different entries and a single branch would conflate
// them.
func TestRenderNotesReversalsInBothDirections(cur realm, t *testing.T) {
	o := chart(cur, "bkrevnote")
	id := postAs(cur, o, "1000", "4000", 10, "original")
	rid := reverseAs(cur, o, id, "the reversal")

	out := Render(o.String())
	uassert.True(t, strings.Contains(out, "reverses #"+strconv.FormatUint(id, 10)))
	uassert.True(t, strings.Contains(out, "| reversed |"))

	// And they are on the right rows: the reversal's row carries "reverses",
	// the original's carries "reversed".
	iOrig := strings.Index(out, "| original |")
	iRev := strings.Index(out, "| the reversal |")
	uassert.True(t, iOrig >= 0 && iRev >= 0)
	uassert.True(t, iRev < iOrig, "newest first, so the reversal is above")
	_ = rid
}

func TestRenderShowsTheClosedThroughHeight(cur realm, t *testing.T) {
	o := chart(cur, "bkrenderclose")
	testing.SkipHeights(3)
	seal := Height() - 1
	closeAs(cur, o, seal)

	out := Render(o.String())
	uassert.True(t, strings.Contains(out,
		"closed through | height "+strconv.FormatInt(seal, 10)))
	uassert.False(t, strings.Contains(out, "never closed"))
}

// ---------------------------------------------------------------------------
// Getters on an absent subject
// ---------------------------------------------------------------------------

// TestAbsentIsNotZero pins which getters ANSWER for a missing subject and
// which REFUSE, because the two are different contracts and a caller cannot
// tell them apart from the signature alone.
func TestAbsentIsNotZero(cur realm, t *testing.T) {
	ghost := addr("bkghost")
	uassert.False(t, HasBook(ghost))

	// These answer. The second result is what carries "absent".
	v, ok := Balance(ghost, "1000")
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)
	v, ok = RawBalance(ghost, "1000")
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)
	uassert.False(t, HasAccount(ghost, "1000"))

	// These refuse, because they have no "absent" channel to answer on.
	// They take no realm parameter, so the panic is LOCAL and Aborts* cannot
	// see it — Panics* is the right family here.
	uassert.PanicsContains(t, cur, "no book for",
		func() { Accounts(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { EntryCount(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { OpenedAt(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { IsBalanced(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { Totals(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { ClosedThrough(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { Capacity(ghost) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { IsReversed(ghost, 1) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { AccountInfo(ghost, "1000") })
	uassert.PanicsContains(t, cur, "no book for",
		func() { EntryInfo(ghost, 1) })
	uassert.PanicsContains(t, cur, "no book for",
		func() { EntryLegs(ghost, 1) })

	// On a book that EXISTS, an absent account or entry gets its own message
	// rather than the book one — so a caller can tell which thing is missing.
	o := chart(cur, "bkpresent")
	uassert.PanicsContains(t, cur, "no account 9999",
		func() { AccountInfo(o, "9999") })
	uassert.PanicsContains(t, cur, "no entry 42",
		func() { EntryInfo(o, 42) })
	uassert.PanicsContains(t, cur, "no entry 42",
		func() { EntryLegs(o, 42) })

	// And a present-but-zero account answers ok=true with 0 — which is the
	// whole reason Balance's second result exists.
	z, ok := Balance(o, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(0), z)
}

// ---------------------------------------------------------------------------
// State retrieval across calls
// ---------------------------------------------------------------------------

// TestABookIsRetrievedByOwnerAcrossSeparateCalls exercises the one design
// decision in this realm with no prior art in this portfolio: a
// *journal.Book POINTER stored as an avl.Tree value in realm state.
//
// LIMITATION, stated rather than left to be assumed: a unit test shares one
// process and one heap, so this proves the pointer is RETRIEVED correctly by
// owner key across many separate calls. It does NOT prove persistence across
// transactions, which depends on the VM's storage realm and can only be
// established on chain. That is a named open item in AUDIT.md, not a gap
// this test quietly covers.
func TestABookIsRetrievedByOwnerAcrossSeparateCalls(cur realm, t *testing.T) {
	a := chart(cur, "bkpersista")
	b := chart(cur, "bkpersistb")

	// Interleave writes to two books so a single mis-keyed lookup would send
	// one owner's posting into the other's book.
	for i := 1; i <= 6; i++ {
		postAs(cur, a, "1000", "4000", 100, "a"+strconv.Itoa(i))
		postAs(cur, b, "5000", "2000", 7, "b"+strconv.Itoa(i))
	}

	uassert.Equal(t, 6, EntryCount(a))
	uassert.Equal(t, 6, EntryCount(b))

	da, ca := Totals(a)
	uassert.Equal(t, int64(600), da)
	uassert.Equal(t, int64(600), ca)
	db, cb := Totals(b)
	uassert.Equal(t, int64(42), db)
	uassert.Equal(t, int64(42), cb)

	// a has no rent and b has no cash movement, so a crossed lookup would
	// show up here as a non-zero balance on the wrong account.
	rentA, _ := Balance(a, "5000")
	uassert.Equal(t, int64(0), rentA)
	cashB, _ := Balance(b, "1000")
	uassert.Equal(t, int64(0), cashB)

	uassert.True(t, IsBalanced(a))
	uassert.True(t, IsBalanced(b))
	_, _, agreesA := rederiveAs(cur, a)
	uassert.True(t, agreesA)
	_, _, agreesB := rederiveAs(cur, b)
	uassert.True(t, agreesB)
}

// TestHeightIsTheChainsClock pins the clock source. Entries are dated with
// runtime.ChainHeight(), and Height() is exposed so a caller can predict
// what CloseThrough will seal — if those two ever diverge, a caller sealing
// "the present" would seal the wrong block.
func TestHeightIsTheChainsClock(cur realm, t *testing.T) {
	o := chart(cur, "bkclock")

	h := Height()
	id := postAs(cur, o, "1000", "4000", 1, "")
	at, _, _, _, _ := EntryInfo(o, id)
	uassert.Equal(t, h, at)

	testing.SkipHeights(10)
	uassert.Equal(t, h+10, Height())
	id2 := postAs(cur, o, "1000", "4000", 1, "")
	at2, _, _, _, _ := EntryInfo(o, id2)
	uassert.Equal(t, h+10, at2)
	uassert.True(t, at2 > at)
}

// ---------------------------------------------------------------------------
// Terms the first sabotage run found uncovered
// ---------------------------------------------------------------------------
//
// Every test below closes a term tools/test_books_sabotage.sh reported
// UNCAUGHT on its first run, over a suite that was already green, linted and
// audited. Five of the ten had a test whose NAME claimed the coverage, which
// is the finding worth recording: TestCapacityCountsDownFromTheDeclaredCaps
// asserts against this realm's own constants rather than the engine's caps,
// TestCellTruncatesBeforeEscapingAtTheRuneBoundary proved the ORDERING with
// an all-ASCII probe on which the byte cut and the rune cut agree,
// TestRenderSanitizesEveryCallerSuppliedString covered the name and memo
// columns but neither the code column nor the heading, TestAbsentIsNotZero
// exercised RawBalance on an absent BOOK and never on an absent ACCOUNT in a
// present book, and TestKindIsDerivedFromTheLeadingDigit pinned KindOf's
// valid half plus OpenAccount's refusal while leaving KindOf's own "invalid"
// return unasserted.

// TestOpenBookHandsJournalTheCapsInTheRightOrder reaches past Capacity to the
// engine, because Capacity is computed from this realm's own two constants and
// so reads identically whether or not they were handed to journal.MustNew the
// right way round. Swapped, a book would accept 4096 accounts and refuse the
// 129th ENTRY — and Capacity would still count down from 128/4096 the whole
// way, reporting headroom that does not exist.
func TestOpenBookHandsJournalTheCapsInTheRightOrder(cur realm, t *testing.T) {
	o := addr("bkcaporder")
	openAs(cur, o)

	b, ok := book(o)
	uassert.True(t, ok, "the book must exist")
	uassert.Equal(t, MaxAccountsPerBook, b.MaxAccounts(),
		"journal's chart cap must be this realm's ACCOUNTS cap")
	uassert.Equal(t, MaxEntriesPerBook, b.MaxEntries(),
		"journal's journal cap must be this realm's ENTRIES cap")

	// The two constants must differ, or the assertions above hold under a
	// swap and prove nothing. This is the precondition, not a style check.
	uassert.False(t, MaxAccountsPerBook == MaxEntriesPerBook,
		"precondition: the two caps must differ for the order to be observable")

	// And the realm's reported headroom must agree with the engine's, which
	// is the consequence a caller actually sees.
	a, e := Capacity(o)
	uassert.Equal(t, b.MaxAccounts()-b.AccountCount(), a)
	uassert.Equal(t, b.MaxEntries()-b.EntryCount(), e)
}

// TestKindOfReportsInvalidRatherThanBucketing pins the "invalid" string KindOf
// documents, and NOTHING MORE — which is the correction, because the first
// version of this test claimed to prove KindOf honours kindFromCode's ok, and
// its own precondition refuted that claim on the first run.
//
// kindFromCode returns `0, false` on both of its failure paths, and
// journal.Kind's String() names the zero Kind "invalid". So
// `k, _ := kindFromCode(code); return k.String()` is byte-identical to the
// guarded form on every input: the `!ok` branch is REDUNDANT, not untested. A
// test asserting it was covered would be a false pass, so the harness case is
// withdrawn instead and the reason recorded in
// tools/test_books_sabotage.sh's not-sabotageable list.
//
// The redundancy is a coincidence of two packages' independent choices, so the
// precondition is kept and inverted rather than deleted: if journal ever
// renames the zero Kind, this assertion fails, the guard becomes load-bearing,
// and the sabotage case should come back.
func TestKindOfReportsInvalidRatherThanBucketing(t *testing.T) {
	for _, bad := range []string{"", "0", "6", "9", "abc", " 1000", "-1"} {
		uassert.Equal(t, "invalid", KindOf(bad), "KindOf("+bad+")")
	}
	var zero journal.Kind
	uassert.Equal(t, "invalid", zero.String(),
		"KindOf's `!ok` branch is redundant ONLY because the zero Kind names "+
			"itself the same way; if journal changes that, restore the case")
}

// TestPostMultiEnforcesTheMemoBoundAndIsDatedByTheChain covers the two terms
// PostSimple has tested and PostMulti did not. They are separate assertions in
// one test because they share a book, not because they are one claim.
func TestPostMultiEnforcesTheMemoBoundAndIsDatedByTheChain(cur realm, t *testing.T) {
	o := chart(cur, "bkmultiterms")

	// The callback is `func()` capturing this frame's cur, NOT `func(cur realm)`.
	// The shadowing form was the first draft and it failed with "no book for
	// this address": a fresh cur is a fresh frame, and SetRealm records its
	// override PER FRAME INDEX, so the staged caller was gone by the time the
	// entrypoint read cur.Previous(). The HARNESS NOTES at the top of this file
	// say exactly that; this is the third assertion in the portfolio to learn
	// it by failing rather than by reading.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "books: memo too long", func() {
		PostMulti(cross(cur), "1000:D:5,4000:C:5", strings.Repeat("m", MaxMemoLen+1))
	})

	// Exactly at the bound is accepted — without this the guard could be
	// `>=` and the refusal above would still fire.
	okID := multiAs(cur, o, "1000:D:5,4000:C:5", strings.Repeat("m", MaxMemoLen))
	_, memo, _, _, _ := EntryInfo(o, okID)
	uassert.Equal(t, MaxMemoLen, len(memo))

	testing.SkipHeights(7)
	h := Height()
	id := multiAs(cur, o, "1000:D:5,4000:C:5", "dated")
	at, _, _, _, _ := EntryInfo(o, id)
	uassert.Equal(t, h, at, "PostMulti must date the entry with the chain height")
	// The height must differ from the id, or dating with the id would pass.
	uassert.False(t, at == int64(id),
		"precondition: the height must differ from the entry id")
}

// TestReverseEnforcesTheMemoBoundAndIsDatedByTheChain is the same pair for
// Reverse, where the id/height confusion is the likelier mistake: Reverse
// already has an id in hand to pass as the `at` argument.
func TestReverseEnforcesTheMemoBoundAndIsDatedByTheChain(cur realm, t *testing.T) {
	o := chart(cur, "bkrevterms")
	victim := postAs(cur, o, "1000", "4000", 5, "original")

	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "books: memo too long", func() {
		Reverse(cross(cur), victim, strings.Repeat("m", MaxMemoLen+1))
	})

	testing.SkipHeights(9)
	h := Height()
	rid := reverseAs(cur, o, victim, "undo")
	at, _, _, reversalOf, _ := EntryInfo(o, rid)
	uassert.Equal(t, h, at, "the reversal must be dated with the chain height")
	uassert.Equal(t, victim, reversalOf)
	uassert.False(t, at == int64(victim),
		"precondition: the height must differ from the reversed entry's id")
	uassert.False(t, at == int64(rid),
		"precondition: the height must differ from the reversal's own id")
}

// TestRawBalanceOfAnAbsentAccountInAPresentBook is the case TestAbsentIsNotZero
// does not reach: there the BOOK is absent, so RawBalance returns on book()'s
// own `!ok` and its per-account branch is never entered.
func TestRawBalanceOfAnAbsentAccountInAPresentBook(cur realm, t *testing.T) {
	o := chart(cur, "bkrawabsent")
	postAs(cur, o, "1000", "4000", 11, "")

	// Present and non-zero first, so "ok=false" below cannot be a book that
	// simply answers false for everything.
	v, ok := RawBalance(o, "1000")
	uassert.True(t, ok)
	uassert.Equal(t, int64(11), v)

	v, ok = RawBalance(o, "9999")
	uassert.False(t, ok, "an absent account must answer ok=false, not a zero delta")
	uassert.Equal(t, int64(0), v)

	// Balance's cooked twin, for the same reason and on the same code.
	v, ok = Balance(o, "9999")
	uassert.False(t, ok)
	uassert.Equal(t, int64(0), v)
}

// TestCellCutsOnARuneBoundaryNotAByteBoundary is the multibyte half of
// TestCellTruncatesBeforeEscapingAtTheRuneBoundary, which proves the ORDERING
// of truncate and escape and cannot prove the BOUNDARY: its probe is all
// ASCII, where len(s) equals len([]rune(s)) and s[:48] and string(r[:48]) are
// the same bytes. The byte cut survived it untouched.
//
// Two things about the probe, both arrived at by failing first:
//
//   - MaxNameLen is 128 BYTES, so a 60-rune name of 3-byte glyphs is 180
//     bytes and OpenAccount refuses it before cell() is ever reached. The
//     first draft of this test panicked there. 2-byte runes keep it inside
//     the bound.
//   - The name must START with one ASCII byte, or the test proves less than
//     it says. With an all-2-byte name the 48-byte cut lands at byte 48,
//     which is a rune boundary, and no rune is halved — the cuts still differ
//     in LENGTH but not in validity. One leading byte shifts every boundary
//     odd, so byte 48 falls INSIDE a rune and the cut emits a partial one.
func TestCellCutsOnARuneBoundaryNotAByteBoundary(cur realm, t *testing.T) {
	o := addr("bkruneboundary")
	openAs(cur, o)

	const glyph = "é" // 2 bytes
	name := "a" + strings.Repeat(glyph, 60)
	uassert.Equal(t, 61, len([]rune(name)), "precondition: 61 runes")
	uassert.Equal(t, 121, len(name), "precondition: 121 bytes, within MaxNameLen")
	uassert.True(t, len(name) <= MaxNameLen,
		"precondition: the probe must survive OpenAccount's own bound")
	uassert.True(t, len([]rune(name)) > 48,
		"precondition: the name must exceed the 48-rune cut, or nothing truncates")
	acctAs(cur, o, "1000", name)

	out := Render(o.String())

	// The rune cut's output, computed the way cell() computes it.
	r := []rune(name)
	wantCell := string(r[:48]) + "…"
	uassert.True(t, strings.Contains(out, wantCell),
		"the cell must carry the first 48 RUNES then the ellipsis")

	// The byte cut's output, computed the way the sabotage computes it. This
	// is the discrimination: both strings are derived from the same name, so
	// one being present and the other absent cannot be satisfied by anything
	// but the boundary the code actually used.
	byteCell := name[:48] + "…"
	uassert.False(t, strings.Contains(out, byteCell),
		"the 48-BYTE cut's output must not appear")
	uassert.False(t, wantCell == byteCell,
		"precondition: the two cuts must produce different strings")

	// And the halved rune's first byte must not reach the output on its own.
	// A bare 0xC3 is not the replacement character — it is an invalid byte
	// sequence that a reader's decoder turns into one — so the assertion is
	// on the byte, not on U+FFFD, which would never have matched.
	uassert.False(t, strings.Contains(out, name[47:48]+"…"),
		"a halved rune's leading byte reached the output")
}

// TestRenderSanitizesTheAccountCodeAndTheOwnerHeading covers the two
// caller-influenced strings TestRenderSanitizesEveryCallerSuppliedString does
// not reach. The code is the sharper of the pair: it is wrapped in BACKTICKS,
// and a backtick span does not protect a pipe from GFM's table parser, so the
// `| ` + "`" + ` form reads as safe and is not.
func TestRenderSanitizesTheAccountCodeAndTheOwnerHeading(cur realm, t *testing.T) {
	o := addr("bkcodesanitize")
	openAs(cur, o)

	// v1 accepted any code that began 1-5, so a pipe was a legal account code
	// and this test proved the code cell escaped it. v2 (audit W5B-2) refuses
	// the pipe at OpenAccount, which is now the first line of defence; cell()
	// still sanitizes the code as the second, and the table must stay well
	// formed for a code using every non-alphanumeric character v2 allows.
	testing.SetRealm(testing.NewUserRealm(o))
	uassert.AbortsContains(t, cur, "account code may contain only",
		func() { OpenAccount(cross(cur), "1000|x", "Cash") })
	uassert.False(t, HasAccount(o, "1000|x"))
	acctAs(cur, o, "1000.a_b-c", "Cash")
	acctAs(cur, o, "4000", "Sales")
	postAs(cur, o, "1000.a_b-c", "4000", 1, "")

	out := Render(o.String())
	rows := tableRows(out, "## Chart of accounts")
	uassert.True(t, len(rows) >= 4, "header, rule and two account rows")
	for i, r := range rows {
		uassert.Equal(t, unescapedPipes(rows[0]), unescapedPipes(r),
			"chart row "+strconv.Itoa(i)+" column count: "+r)
	}

	// The heading. A real caller address cannot contain a metacharacter, so
	// the sanitize call there is defence in depth — which is exactly why
	// nothing was proving it was still present. A test address can.
	forged := address("g1heading|**x**")
	openAs(cur, forged)
	head := Render(forged.String())
	uassert.True(t, strings.Contains(head, "# Book of "),
		"precondition: the heading branch must be the one rendered")
	uassert.False(t, strings.Contains(head, "**x**"),
		"the owner string reaches the heading unsanitized")
	uassert.True(t, strings.Contains(head, "\\*\\*x\\*\\*"),
		"and it must arrive ESCAPED rather than merely altered")
}

// ---------------------------------------------------------------------------
// Codes -- the account enumerator
// ---------------------------------------------------------------------------

// TestCodesEnumeratesTheWholeChartInAscendingOrder pins the ORDER explicitly
// rather than comparing sets. Ascending code order is the contract a paging
// consumer relies on to know it has seen everything: with an unordered
// enumerator, `from` cannot mean anything and paging silently skips or
// repeats. A set-equality assertion would pass against a shuffled result.
func TestCodesEnumeratesTheWholeChartInAscendingOrder(cur realm, t *testing.T) {
	o := chart(cur, "codes-order")

	got := Codes(o, "", MaxAccountsPerBook)
	uassert.Equal(t, 4, len(got), "the chart's four accounts")
	uassert.Equal(t, "1000", got[0])
	uassert.Equal(t, "2000", got[1])
	uassert.Equal(t, "4000", got[2])
	uassert.Equal(t, "5000", got[3])

	// And the order is asserted as a property, not only as four literals, so
	// a chart built in another order is still covered.
	for i := 1; i < len(got); i++ {
		uassert.True(t, got[i-1] < got[i],
			"codes must ascend: "+got[i-1]+" then "+got[i])
	}

	// Codes agrees with the counter that was previously the only answer.
	uassert.Equal(t, Accounts(o), len(got),
		"the enumerator and the count must describe the same chart")
}

// TestCodesInsertionOrderDoesNotLeakIntoTheResult opens a chart whose codes
// are added in DESCENDING order. The avl tree sorts them, so this proves the
// ordering comes from the structure rather than from how the owner happened
// to build the chart.
func TestCodesInsertionOrderDoesNotLeakIntoTheResult(cur realm, t *testing.T) {
	o := addr("codes-insertion")
	openAs(cur, o)
	acctAs(cur, o, "5000", "Rent")
	acctAs(cur, o, "4000", "Sales")
	acctAs(cur, o, "2000", "Accounts payable")
	acctAs(cur, o, "1000", "Cash")

	got := Codes(o, "", MaxAccountsPerBook)
	uassert.Equal(t, 4, len(got))
	uassert.Equal(t, "1000", got[0], "built last, enumerated first")
	uassert.Equal(t, "5000", got[3], "built first, enumerated last")
}

// TestCodesLimitIsHonouredAndNonPositiveReturnsNothing covers the whole
// limit domain: below, at, above, and the two non-positive cases. The
// negative case is separate from zero because a `limit <= 0` written as
// `limit == 0` passes the zero test and returns a negative-capacity slice.
func TestCodesLimitIsHonouredAndNonPositiveReturnsNothing(cur realm, t *testing.T) {
	o := chart(cur, "codes-limit")

	uassert.Equal(t, 0, len(Codes(o, "", 0)), "limit 0 returns nothing")
	uassert.Equal(t, 0, len(Codes(o, "", -1)), "limit -1 returns nothing")
	uassert.Equal(t, 0, len(Codes(o, "", -MaxAccountsPerBook)),
		"a large negative limit returns nothing")

	uassert.Equal(t, 1, len(Codes(o, "", 1)), "limit 1 truncates to one")
	uassert.Equal(t, "1000", Codes(o, "", 1)[0], "and it is the FIRST code")
	uassert.Equal(t, 3, len(Codes(o, "", 3)), "limit below the chart size")
	uassert.Equal(t, 4, len(Codes(o, "", 4)), "limit exactly the chart size")
	uassert.Equal(t, 4, len(Codes(o, "", 5)), "limit just above")

	// Above the cap is clamped to the cap, which for a 4-account chart is
	// indistinguishable in LENGTH from not clamping. What it must not do is
	// panic or over-allocate, so the assertion is that the result is still
	// exactly the chart.
	big := Codes(o, "", MaxAccountsPerBook*100)
	uassert.Equal(t, 4, len(big), "a limit far above the cap still returns the chart")
	uassert.Equal(t, "5000", big[3])
}

// TestCodesFromIsInclusiveAndPagesTheWholeChart is the paging contract. The
// loop reconstructs the chart one code at a time using only the documented
// protocol -- pass the last code back as `from` -- and asserts the
// reconstruction equals the single-call enumeration. That catches an
// off-by-one in either direction: an EXCLUSIVE `from` would drop codes, and
// a page size that failed to advance would loop forever.
func TestCodesFromIsInclusiveAndPagesTheWholeChart(cur realm, t *testing.T) {
	o := chart(cur, "codes-paging")
	all := Codes(o, "", MaxAccountsPerBook)

	uassert.Equal(t, "1000", Codes(o, "1000", 1)[0],
		"from is INCLUSIVE: the named code is returned, not skipped")
	uassert.Equal(t, "2000", Codes(o, "2000", MaxAccountsPerBook)[0])

	// A `from` that names no account starts at the next code above it.
	uassert.Equal(t, "2000", Codes(o, "1500", MaxAccountsPerBook)[0],
		"a from between codes starts at the next one")
	uassert.Equal(t, "1000", Codes(o, "0", MaxAccountsPerBook)[0],
		"a from below every code starts at the first")

	// A `from` above every code is empty, not an error and not the whole
	// chart. "9999" sorts above every code in this chart.
	uassert.Equal(t, 0, len(Codes(o, "9999", MaxAccountsPerBook)),
		"a from above every code enumerates nothing")

	// Page the chart two at a time, following the documented protocol.
	seen := []string{}
	from := ""
	for i := 0; i < len(all)+2; i++ { // +2 headroom so a stall is visible
		page := Codes(o, from, 2)
		if len(page) == 0 {
			break
		}
		for _, c := range page {
			// from is inclusive, so the first code of every page after the
			// first repeats the previous page's last. Skip the repeat.
			if len(seen) > 0 && c == seen[len(seen)-1] {
				continue
			}
			seen = append(seen, c)
		}
		next := page[len(page)-1]
		if next == from {
			break // no advance; the loop would not terminate
		}
		from = next
	}
	uassert.Equal(t, len(all), len(seen), "paging must see every code exactly once")
	for i := range all {
		uassert.Equal(t, all[i], seen[i], "paging order must match a single call")
	}
}

// TestCodesIsOwnerScopedAndRefusesAnUnopenedBook proves the enumerator did
// not become a cross-owner read. This realm deliberately exposes no
// cross-owner aggregate, and an enumerator is exactly the shape that would
// accidentally provide one.
func TestCodesIsOwnerScopedAndRefusesAnUnopenedBook(cur realm, t *testing.T) {
	a := chart(cur, "codes-owner-a")

	b := addr("codes-owner-b")
	openAs(cur, b)
	acctAs(cur, b, "1500", "Inventory")

	uassert.Equal(t, 4, len(Codes(a, "", MaxAccountsPerBook)))
	bCodes := Codes(b, "", MaxAccountsPerBook)
	uassert.Equal(t, 1, len(bCodes), "b's chart is b's alone")
	uassert.Equal(t, "1500", bCodes[0])

	// A's codes must not appear under b, which a shared-tree bug would do.
	for _, c := range bCodes {
		uassert.False(t, c == "1000" || c == "2000" || c == "4000" || c == "5000",
			"a's code leaked into b's enumeration: "+c)
	}

	// An address with no book panics rather than reading as an empty chart.
	// An empty slice would say "this owner has no accounts", which is a
	// different and false claim.
	uassert.PanicsContains(t, cur, "books: no book for", func() {
		Codes(addr("codes-never-opened"), "", MaxAccountsPerBook)
	})
}

// TestCodesOfAnEmptyChartIsEmptyNotAPanic separates the two cases the
// previous test puts side by side: an owner WITH a book and NO accounts is a
// legitimate empty enumeration, and must not be confused with having no book.
func TestCodesOfAnEmptyChartIsEmptyNotAPanic(cur realm, t *testing.T) {
	o := addr("codes-empty-chart")
	openAs(cur, o)

	uassert.True(t, HasBook(o), "precondition: the book exists")
	uassert.Equal(t, 0, Accounts(o), "precondition: and holds no accounts")
	uassert.Equal(t, 0, len(Codes(o, "", MaxAccountsPerBook)),
		"an opened book with no accounts enumerates empty")
}

// ---------------------------------------------------------------------------
// Equation -- and the proof that its third result is vacuous
// ---------------------------------------------------------------------------

// TestEquationPartitionsTheChartByKind asserts the two FIGURES, which are
// the part of Equation that carries information. They are checked against
// hand-computed sums rather than against each other, so a bug that moved an
// account from one side to the other -- the one thing this function exists to
// get right -- is caught.
func TestEquationPartitionsTheChartByKind(cur realm, t *testing.T) {
	o := chart(cur, "equation-partition")

	// Sell for 300 on credit, then pay 100 rent in cash.
	//   1000 Cash      asset      debit-normal
	//   2000 Payable   liability  credit-normal
	//   4000 Sales     revenue    credit-normal
	//   5000 Rent      expense    debit-normal
	postAs(cur, o, "1000", "4000", 300, "sale for cash")
	postAs(cur, o, "5000", "1000", 100, "rent paid in cash")

	// Raw deltas, by hand:
	//   1000 Cash : +300 -100 = +200   (debit-normal)
	//   5000 Rent : +100              (debit-normal)
	//   4000 Sales: -300              (credit-normal)
	//   2000 Pay  :    0              (credit-normal, untouched)
	dn, cn, offsets := Equation(o)
	uassert.Equal(t, int64(300), dn, "assets 200 + expenses 100")
	uassert.Equal(t, int64(-300), cn, "revenue -300, payable 0")
	uassert.True(t, offsets)

	// The figures must disagree with Totals, or this accessor is redundant.
	// Totals is kind-blind: 400 debits and 400 credits posted.
	debits, credits := Totals(o)
	uassert.Equal(t, int64(400), debits)
	uassert.Equal(t, int64(400), credits)
	uassert.False(t, dn == debits,
		"Equation's debit-normal sum must not merely restate Totals' debits")
}

// TestEquationOffsetsIsVACUOUSLYTrue is the point of this block, and it is
// written to FAIL if the vacuity ever stops holding.
//
// §7b's standing rule is that a predicate which is constant under current
// conditions is evidence of nothing, and that the tool must say so rather
// than quote the raw boolean. Equation's `offsets` is that shape here: the
// kind partition is total, so debitNormal + creditNormal is identically
// totalDebits - totalCredits, and this realm refuses an unbalanced entry.
//
// So this test does NOT assert `offsets == true` and call it a check -- that
// assertion cannot fail and would read green forever. It asserts the
// IDENTITY that makes it vacuous, across charts chosen to break it if
// anything could: a contra account carrying the wrong-signed delta, a chart
// of one kind only, and a nonsensical classification.
func TestEquationOffsetsIsVACUOUSLYTrue(cur realm, t *testing.T) {
	// A chart classified nonsensically: rent (expense) credited and sales
	// (revenue) debited, i.e. every posting on its unnatural side. A real
	// classification check would object to this chart.
	o := chart(cur, "equation-vacuous")
	postAs(cur, o, "4000", "5000", 700, "revenue debited, expense credited")

	dn, cn, offsets := Equation(o)
	uassert.Equal(t, int64(-700), dn, "the expense carries a NEGATIVE raw delta")
	uassert.Equal(t, int64(700), cn, "and the revenue a positive one")
	uassert.True(t, offsets,
		"offsets is true even for a chart classified backwards -- THIS IS THE VACUITY")

	// The identity, asserted directly. This is the real claim.
	uassert.Equal(t, int64(0), dn+cn,
		"the kind partition is total, so the two sums always cancel")
	debits, credits := Totals(o)
	uassert.Equal(t, debits-credits, dn+cn,
		"and they cancel BECAUSE the book balances, not because kinds agree")

	// A single-kind chart: both accounts debit-normal. If the partition
	// were not total, this is where a code would fall through both sums.
	s := addr("equation-one-kind")
	openAs(cur, s)
	acctAs(cur, s, "1000", "Cash")
	acctAs(cur, s, "1500", "Inventory")
	postAs(cur, s, "1000", "1500", 50, "both legs debit-normal")
	sdn, scn, soffsets := Equation(s)
	uassert.Equal(t, int64(0), sdn, "+50 and -50, both debit-normal")
	uassert.Equal(t, int64(0), scn, "no credit-normal account exists")
	uassert.True(t, soffsets)
	uassert.Equal(t, int64(0), sdn+scn, "the identity holds with one kind too")

	// An untouched chart is the degenerate case and must not be the only
	// evidence: (0, 0, true) is what a stub returning zeros would produce.
	e := addr("equation-untouched")
	openAs(cur, e)
	edn, ecn, eoffsets := Equation(e)
	uassert.Equal(t, int64(0), edn)
	uassert.Equal(t, int64(0), ecn)
	uassert.True(t, eoffsets)
	uassert.False(t, dn == edn,
		"a posted chart must differ from an empty one, or this proves nothing")
}

// TestEquationIsOwnerScopedAndRefusesAnUnopenedBook mirrors the Codes case.
func TestEquationIsOwnerScopedAndRefusesAnUnopenedBook(cur realm, t *testing.T) {
	a := chart(cur, "equation-owner-a")
	postAs(cur, a, "1000", "4000", 900, "a's sale")

	b := chart(cur, "equation-owner-b")
	postAs(cur, b, "1000", "4000", 11, "b's sale")

	adn, _, _ := Equation(a)
	bdn, _, _ := Equation(b)
	uassert.Equal(t, int64(900), adn)
	uassert.Equal(t, int64(11), bdn)
	uassert.False(t, adn == bdn, "the two books must not share a sum")

	uassert.PanicsContains(t, cur, "books: no book for", func() {
		// 15 bytes. testutils.TestAddress refuses a label over 20, and it
		// does so by panicking with "address name cannot be greater than 20
		// bytes" -- which PanicsContains then reports as a wrong expectation
		// string. "equation-never-opened" is 21 and failed exactly that way.
		Equation(addr("eq-never-opened"))
	})
}
