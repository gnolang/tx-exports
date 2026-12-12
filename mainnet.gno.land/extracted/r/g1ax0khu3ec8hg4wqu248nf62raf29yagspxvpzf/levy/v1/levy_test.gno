package levy

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1ax0khu3ec8hg4wqu248nf62raf29yagspxvpzf/levy/v1"

var (
	realmAddr = chain.PackageAddress(pkgPath)
	organiser = testutils.TestAddress("organiser")
	vendor    = testutils.TestAddress("vendor")
	ada       = testutils.TestAddress("ada")
	bayo      = testutils.TestAddress("bayo")
	chi       = testutils.TestAddress("chi")
	stranger  = testutils.TestAddress("stranger")
)

const gn = 1_000_000 // 1 GNOT in ugnot

func reset() {
	levies = avl.Tree{}
	usedInvoices = avl.Tree{}
	nextID = 0
}

// fund attaches amt ugnot to the next call (0 = nothing). The test banker
// does not move OriginSend coins, so we mint them to the realm. SetRealm is
// frame-scoped, so callers set the caller themselves in the same frame.
func fund(amt int64) {
	if amt > 0 {
		coins := chain.Coins{chain.NewCoin("ugnot", amt)}
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr, coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func balance(a address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoins(a).AmountOf("ugnot")
}

func lastLog(id int) string {
	l := mustGet(id)
	return l.log[len(l.log)-1]
}

// newFunded creates a 100 GNOT levy (bonus 5) funded by ada 50, bayo 30, chi 20.
func newFunded(cur realm, t *testing.T) int {
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(5 * gn)
	id := CreateLevy(cross(cur), "Transformer for Ekpan Close", vendor, 100*gn, 24, "40,30,30")
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(50 * gn)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(30 * gn)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(chi))
	fund(20 * gn)
	Pledge(cross(cur), id)
	uassert.Equal(t, "funded", Status(id))
	return id
}

func invoice(cur realm, id int, ref string, amt int64) string {
	testing.SetRealm(testing.NewUserRealm(vendor))
	fund(0)
	return SubmitInvoice(cross(cur), id, ref, amt)
}

func vote(cur realm, who address, id int, approve bool) string {
	testing.SetRealm(testing.NewUserRealm(who))
	fund(0)
	return Vote(cross(cur), id, approve, CurrentTerms(id))
}

// ---------------------------------------------------------------------------

func TestHappyPath(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	before := balance(vendor)

	uassert.Equal(t, "", invoice(cur, id, "INV-001", 40*gn))
	uassert.Equal(t, "", vote(cur, ada, id, true)) // 50% is not a majority
	uassert.Equal(t, int64(0), mustGet(id).Paid)
	uassert.Equal(t, "", vote(cur, chi, id, true)) // 70% -> paid
	uassert.Equal(t, int64(40*gn), balance(vendor)-before)

	uassert.Equal(t, "", invoice(cur, id, "INV-002", 30*gn))
	vote(cur, ada, id, true)
	vote(cur, bayo, id, true)
	uassert.Equal(t, "", invoice(cur, id, "INV-003", 30*gn))
	vote(cur, ada, id, true)
	vote(cur, chi, id, true)
	uassert.Equal(t, "complete", Status(id))
	uassert.Equal(t, int64(100*gn), balance(vendor)-before)

	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(0)
	ReclaimBonus(cross(cur), id)
	uassert.True(t, strings.Contains(Render(""), "Transformer for Ekpan Close"))
	uassert.True(t, strings.Contains(Render("1"), "PAID"))
}

func TestFailedLevyRefundsWithBonus(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(10 * gn)
	id := CreateLevy(cross(cur), "Borehole", vendor, 200*gn, 1, "100")
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(60 * gn)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(40 * gn)
	Pledge(cross(cur), id)

	testing.SkipHeights(721) // past the 1h deadline
	uassert.Equal(t, "failed", Status(id))

	a0, b0 := balance(ada), balance(bayo)
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(0)
	ClaimRefund(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(0)
	ClaimRefund(cross(cur), id)
	uassert.Equal(t, int64(66*gn), balance(ada)-a0)  // 60 + 6 bonus
	uassert.Equal(t, int64(44*gn), balance(bayo)-b0) // 40 + 4 bonus

	testing.SetRealm(testing.NewUserRealm(ada))
	fund(0)
	uassert.AbortsWithMessage(t, cur, "assurance: refund already claimed", func() { ClaimRefund(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(0)
	uassert.AbortsWithMessage(t, cur, "assurance: no pledge from this address", func() { ClaimRefund(cross(cur), id) })
}

// ---------------------------------------------------------------------------
// Attack suite: every attack must be refused, and refusals must be logged.

func TestAttackFakeVendor(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(0)
	r := SubmitInvoice(cross(cur), id, "X-1", 10*gn)
	uassert.True(t, strings.HasPrefix(r, "UNAPPROVED_PAYEE"))
	uassert.True(t, strings.Contains(lastLog(id), "REFUSED_INVOICE"))
}

func TestAttackLookalikeAddress(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	v := vendor.String()
	// Same first 7 and last 4 characters, different middle.
	fake := address(v[:7] + strings.Repeat("q", len(v)-11) + v[len(v)-4:])
	uassert.True(t, looksLike(fake, vendor))
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(0)
	r := ProposeVendorChange(cross(cur), id, fake)
	uassert.True(t, strings.HasPrefix(r, "LOOKALIKE"))
	uassert.Equal(t, address(""), mustGet(id).PendingVendor)

	// The lookalike also cannot invoice.
	testing.SetRealm(testing.NewUserRealm(fake))
	r = SubmitInvoice(cross(cur), id, "X-1", 10*gn)
	uassert.True(t, strings.HasPrefix(r, "LOOKALIKE"))
}

func TestAttackDuplicateInvoice(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	invoice(cur, id, "INV-001", 40*gn)
	vote(cur, ada, id, true)
	vote(cur, bayo, id, true)
	r := invoice(cur, id, "INV-001", 30*gn)
	uassert.True(t, strings.HasPrefix(r, "DUPLICATE_INVOICE"))
}

func TestAttackOverQuote(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	r := invoice(cur, id, "INV-BIG", 41*gn) // cap is 40
	uassert.True(t, strings.HasPrefix(r, "OVER_QUOTE"))
	uassert.Equal(t, MsPending, mustGet(id).Milestones[0].Status)
}

func TestAttackStaleTermsHash(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	invoice(cur, id, "INV-001", 40*gn)
	// A web page shows 4 GNOT but the invoice is 40: the hash won't match.
	shown := TermsHash(id, 0, vendor, 4*gn, "INV-001")
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(0)
	r := Vote(cross(cur), id, true, shown)
	uassert.True(t, strings.HasPrefix(r, "TERMS_MISMATCH"))
	uassert.Equal(t, int64(0), mustGet(id).Milestones[0].For)
}

func TestAttackNonPledgerAndDoubleVote(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	invoice(cur, id, "INV-001", 40*gn)
	uassert.Equal(t, "NOT_A_PLEDGER", vote(cur, stranger, id, true))
	vote(cur, bayo, id, true)
	uassert.Equal(t, "ALREADY_VOTED", vote(cur, bayo, id, true))
	uassert.Equal(t, int64(30*gn), mustGet(id).Milestones[0].For)
}

func TestAttackReleaseBeforeQuorum(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	invoice(cur, id, "INV-001", 40*gn)
	vote(cur, chi, id, true)
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(0)
	uassert.Equal(t, "QUORUM_NOT_MET", Release(cross(cur), id))
	uassert.Equal(t, int64(0), mustGet(id).Paid)
}

func TestAttackSwapVendorDuringPayout(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	invoice(cur, id, "INV-001", 40*gn)
	vote(cur, ada, id, true)
	// Organiser tries to swap in a new wallet before the last approval lands.
	newV := testutils.TestAddress("cousin")
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(0)
	uassert.Equal(t, "", ProposeVendorChange(cross(cur), id, newV))
	r := vote(cur, chi, id, true) // majority approves, but payouts are frozen
	uassert.True(t, strings.HasPrefix(r, "VENDOR_CHANGE_PENDING"))
	uassert.Equal(t, int64(0), mustGet(id).Paid)

	// Residents veto the swap; the approved payment can now be released.
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(0)
	VetoVendorChange(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ada))
	VetoVendorChange(cross(cur), id)
	uassert.Equal(t, address(""), mustGet(id).PendingVendor)
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(0)
	uassert.Equal(t, "", Release(cross(cur), id))
	uassert.Equal(t, int64(40*gn), mustGet(id).Paid)
}

func TestVendorChangeCooldown(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	newV := testutils.TestAddress("newvendor")
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(0)
	ProposeVendorChange(cross(cur), id, newV)
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(0)
	uassert.True(t, strings.HasPrefix(FinalizeVendorChange(cross(cur), id), "COOLDOWN"))
	testing.SkipHeights(72*720 + 1)
	uassert.Equal(t, "", FinalizeVendorChange(cross(cur), id))
	uassert.Equal(t, newV, mustGet(id).Vendor)
	// The old vendor can no longer invoice.
	r := invoice(cur, id, "INV-OLD", 10*gn)
	uassert.True(t, strings.HasPrefix(r, "UNAPPROVED_PAYEE"))
}

func TestAttackPledgeAfterFunded(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	testing.SetRealm(testing.NewUserRealm(stranger))
	fund(gn)
	uassert.AbortsWithMessage(t, cur, "assurance: pool is not open", func() { Pledge(cross(cur), id) })
}

func TestAttackOrganiserIsVendor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(5 * gn)
	uassert.AbortsWithMessage(t, cur, "refused: the organiser cannot be the vendor", func() {
		CreateLevy(cross(cur), "Self deal", organiser, 100*gn, 24, "100")
	})
}

func TestAttackTinyBonus(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(4 * gn)
	uassert.AbortsWithMessage(t, cur, "bonus too small: send at least 5000000ugnot", func() {
		CreateLevy(cross(cur), "Cheap bonus", vendor, 100*gn, 24, "100")
	})
}

func TestAbortReturnsUnspentZeroDust(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(organiser))
	fund(6 * gn)
	id := CreateLevy(cross(cur), "Road", vendor, 100*gn+1, 24, "50,50")
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(33 * gn)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(33 * gn)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(chi))
	fund(34*gn + 1)
	Pledge(cross(cur), id)

	invoice(cur, id, "INV-001", 50*gn)
	vote(cur, ada, id, true)
	vote(cur, chi, id, true)
	paid := mustGet(id).Paid

	// Vendor disappears. Residents abort.
	testing.SetRealm(testing.NewUserRealm(ada))
	fund(0)
	VoteAbort(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bayo))
	fund(0)
	VoteAbort(cross(cur), id)
	uassert.Equal(t, "aborted", Status(id))
	uassert.True(t, strings.HasPrefix(invoice(cur, id, "INV-002", 10*gn), "levy was aborted"))

	var got int64
	for _, w := range []address{ada, bayo, chi} {
		b0 := balance(w)
		testing.SetRealm(testing.NewUserRealm(w))
		fund(0)
		ClaimAbortRefund(cross(cur), id)
		got += balance(w) - b0
	}
	uassert.Equal(t, int64(100*gn+1)-paid, got) // every unspent ugnot returned
}

func TestLogIsHashChained(cur realm, t *testing.T) {
	reset()
	id := newFunded(cur, t)
	l := mustGet(id)
	prev := ""
	for _, e := range l.log {
		i := strings.LastIndex(e, "|")
		body, h := e[:i], e[i+1:]
		uassert.Equal(t, sha(prev+"\n"+body), h)
		prev = h
	}
	uassert.Equal(t, prev, LogHead(id))
}

func TestTermsHashStable(t *testing.T) {
	a := TermsHash(1, 0, vendor, 40*gn, "INV-001")
	uassert.Equal(t, a, TermsHash(1, 0, vendor, 40*gn, "INV-001"))
	uassert.NotEqual(t, a, TermsHash(1, 0, vendor, 40*gn+1, "INV-001"))
	uassert.NotEqual(t, a, TermsHash(1, 1, vendor, 40*gn, "INV-001"))
}

func TestSplitCapsSumToQuote(t *testing.T) {
	caps := parseSplit("33,33,34", 100*gn+7)
	var sum int64
	for _, c := range caps {
		sum += c
	}
	uassert.Equal(t, int64(100*gn+7), sum)
}

func sha(s string) string {
	h := sha256Sum([]byte(s))
	return h
}
