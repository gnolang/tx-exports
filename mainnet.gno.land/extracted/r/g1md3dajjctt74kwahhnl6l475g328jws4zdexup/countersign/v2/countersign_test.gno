// Unit tests for Countersign (BUILD-BRIEF.md section 11).
//
// The tests are self-contained: they use only the Gno stdlib, the `chain`
// packages and the `testing` package — no extra dependencies. Test helpers
// below (revive/expectAbort) are a few lines of standard testing idiom.
//
// Setup pattern (as used by the v1.8.1 example realms): each test resets
// the package state, sets the block height, sets the caller realm with
// testing.SetRealm, sets the send envelope with testing.SetOriginSend, and
// calls the crossing functions with cross(cur). On chain the -send credits
// the realm's bank balance; in tests the envelope and the balance are set
// separately, so tests that pay out also fund the realm with
// testing.IssueCoins first.
package countersign

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Fixed test addresses (valid bech32, no keys exist for them).
var (
	buyerAddr  = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	sellerAddr = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	otherAddr  = address("g1wdjkuer9wge97h6lta047h6lta047h6ltfacad")
)

const testAmount = 120000000 // 120 GNOT in ugnot

// realmPkgPath is this realm's package path. It must match the module in
// gnomod.toml; the realm's address is derived from it.
const realmPkgPath = "gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2"

// realmAddr is this realm's address under test.
func realmAddr() address {
	return chain.PackageAddress(realmPkgPath)
}

// hashWithDiff returns 64 lowercase hex chars: 'a' everywhere except at
// index at, which is ch. at == -1 returns 64 'a's.
func hashWithDiff(at int, ch string) string {
	s := ""
	for i := 0; i < 64; i++ {
		if i == at {
			s += ch
		} else {
			s += "a"
		}
	}
	return s
}

func hashA() string {
	return hashWithDiff(-1, "")
}

// resetState clears the realm state and puts the test context at height
// 1000 with an empty send envelope. It does NOT set the caller realm:
// testing.SetRealm overrides the realm of the frame that calls it, so the
// SetRealm call must sit directly in the test function body, not in a
// helper (see X_setContext in the v1.8.1 testing package: it targets the
// first non-testing frame below the call). Each test below therefore calls
// testing.SetRealm(testing.NewUserRealm(buyerAddr)) itself, right after
// resetState().
func resetState() {
	deals = nil
	nextID = 1
	testing.SetHeight(1000)
	testing.SetOriginSend(chain.Coins{})
}

// openTestDeal opens deal 1 as the buyer: 120 GNOT, hashA, 86400 blocks.
// Expiry height is therefore 1000 + 86400 = 87400.
func openTestDeal(cur realm, t *testing.T) {
	t.Helper()
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", testAmount)))
	Open(cross(cur), sellerAddr, hashA(), 86400)
}

// fundRealm credits the realm's bank balance so payouts can move in tests.
// (On chain the -send in Open does this; in tests envelope and balance
// are set separately.)
func fundRealm() {
	testing.IssueCoins(realmAddr(), chain.NewCoins(chain.NewCoin("ugnot", testAmount)))
}

// expectAbort fails the test unless f aborts with exactly want.
// revive is the test runtime's builtin: it runs f and returns the value
// passed to panic, or nil.
func expectAbort(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort with %q, but the call succeeded", want)
	}
	msg, ok := r.(string)
	if !ok || msg != want {
		t.Fatalf("expected abort with %q, got %v", want, r)
	}
}

// readonlyBanker reads balances without a realm capability.
func readonlyBanker() banker.Banker {
	return banker.NewReadonlyBanker()
}

// ---------------------------------------------------------------- firstDiff

func TestFirstDiff(t *testing.T) {
	cases := []struct {
		a, b string
		want int
	}{
		{hashA(), hashA(), -1},               // equal
		{hashWithDiff(0, "b"), hashA(), 0},   // difference at index 0
		{hashWithDiff(63, "b"), hashA(), 63}, // difference at index 63
		{hashWithDiff(10, "b"), hashA(), 10}, // one bit in a single nibble: a=1010, b=1011
		{"", "", -1},                         // empty guard: equal empties
		{"a", "", 0},                         // empty guard: prefix
	}
	for i, c := range cases {
		if got := firstDiff(c.a, c.b); got != c.want {
			t.Fatalf("case %d: firstDiff = %d, want %d", i, got, c.want)
		}
	}
}

// --------------------------------------------------------------------- Open

func TestOpen_EmptyHash(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	expectAbort(t, "hash must be 64 hex characters", func() {
		Open(cross(cur), sellerAddr, "", 86400)
	})
}

func TestOpen_UppercaseHash(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	expectAbort(t, "hash must be lowercase hex", func() {
		Open(cross(cur), sellerAddr, hashWithDiff(0, "A"), 86400)
	})
}

func TestOpen_ShortHash(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	expectAbort(t, "hash must be 64 hex characters", func() {
		Open(cross(cur), sellerAddr, "a3f1", 86400)
	})
}

func TestOpen_ZeroExpiry(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	expectAbort(t, "expiry out of range", func() {
		Open(cross(cur), sellerAddr, hashA(), 0)
	})
}

func TestOpen_NoCoins(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	// resetState leaves an empty send envelope: no funds attached.
	expectAbort(t, "no funds attached", func() {
		Open(cross(cur), sellerAddr, hashA(), 86400)
	})
}

func TestOpen_SelfDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", testAmount)))
	expectAbort(t, "cannot open a deal with yourself", func() {
		Open(cross(cur), buyerAddr, hashA(), 86400)
	})
}

func TestOpen_Success(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	if len(deals) != 1 {
		t.Fatalf("len(deals) = %d, want 1", len(deals))
	}
	d := deals[0]
	if d.ID != 1 {
		t.Fatalf("deal ID = %d, want 1", d.ID)
	}
	if d.Buyer != buyerAddr {
		t.Fatalf("buyer = %v, want %v", d.Buyer, buyerAddr)
	}
	if d.Seller != sellerAddr {
		t.Fatalf("seller = %v, want %v", d.Seller, sellerAddr)
	}
	if d.Amount != testAmount {
		t.Fatalf("amount = %d, want %d", d.Amount, testAmount)
	}
	if d.BuyerHash != hashA() {
		t.Fatalf("buyer hash mismatch")
	}
	if d.Status != Awaiting {
		t.Fatalf("status = %v, want Awaiting", d.Status)
	}
	if d.ExpiryHeight != 87400 {
		t.Fatalf("expiry height = %d, want 87400", d.ExpiryHeight)
	}
	if d.FirstDiff != -1 {
		t.Fatalf("FirstDiff = %d, want -1", d.FirstDiff)
	}
}

// ------------------------------------------------------------------ Release

func TestRelease_WrongCaller(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	// v2: only the seller can release. The buyer calling Release aborts.
	expectAbort(t, "only the seller can release", func() {
		Release(cross(cur), 1, hashA())
	})
	// So does a third party.
	testing.SetRealm(testing.NewUserRealm(otherAddr))
	expectAbort(t, "only the seller can release", func() {
		Release(cross(cur), 1, hashA())
	})
}

func TestRelease_RefusedPersistsState(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	// v2: the seller submits their hash.
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	// Seller hash differs from the buyer hash at byte 28 only.
	sellerHash := hashWithDiff(28, "b")
	// A refusal is a return value, not a panic: the transaction succeeds
	// so the record persists on chain. (A panicking release passed this
	// test in the test VM but was proven on Onyx to revert the record.)
	if got := Release(cross(cur), 1, sellerHash); got != "hashes differ at byte 28" {
		t.Fatalf("Release returned %q, want %q", got, "hashes differ at byte 28")
	}
	// The refusal must be recorded on the deal.
	d := deals[0]
	if d.SellerHash != sellerHash {
		t.Fatalf("seller hash was not persisted after refused release")
	}
	if d.FirstDiff != 28 {
		t.Fatalf("FirstDiff = %d, want 28", d.FirstDiff)
	}
	if d.Status != Matched {
		t.Fatalf("status = %v, want Matched", d.Status)
	}
}

func TestRelease_SuccessMovesFunds(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	// v2: the seller submits the matching hash and claims payment.
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	b := readonlyBanker()
	if got := b.GetCoin(sellerAddr, "ugnot"); got != 0 {
		t.Fatalf("seller balance before release = %d, want 0", got)
	}
	if got := Release(cross(cur), 1, hashA()); got != "released" {
		t.Fatalf("Release returned %q, want %q", got, "released")
	}
	if got := b.GetCoin(sellerAddr, "ugnot"); got != testAmount {
		t.Fatalf("seller balance after release = %d, want %d", got, testAmount)
	}
	if got := b.GetCoin(realmAddr(), "ugnot"); got != 0 {
		t.Fatalf("realm balance after release = %d, want 0", got)
	}
	d := deals[0]
	if d.Status != Released {
		t.Fatalf("status = %v, want Released", d.Status)
	}
	if d.ReleasedAt != 1000 {
		t.Fatalf("ReleasedAt = %d, want 1000", d.ReleasedAt)
	}
}

func TestRelease_DoubleRelease(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	Release(cross(cur), 1, hashA())
	expectAbort(t, "deal is already closed", func() {
		Release(cross(cur), 1, hashA())
	})
}

// ------------------------------------------------------------------- Refund

func TestRefund_BeforeExpiry(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	// Height is still 1000; expiry is 87400.
	expectAbort(t, "expiry has not passed", func() {
		Refund(cross(cur), 1)
	})
}

func TestRefund_AfterExpiry(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	testing.SetHeight(87401)
	Refund(cross(cur), 1)
	b := readonlyBanker()
	if got := b.GetCoin(buyerAddr, "ugnot"); got != testAmount {
		t.Fatalf("buyer balance after refund = %d, want %d", got, testAmount)
	}
	if deals[0].Status != Refunded {
		t.Fatalf("status = %v, want Refunded", deals[0].Status)
	}
}

func TestRefund_WrongCaller(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	testing.SetRealm(testing.NewUserRealm(otherAddr))
	expectAbort(t, "only the buyer can refund", func() {
		Refund(cross(cur), 1)
	})
}

func TestRefund_OnReleasedDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	Release(cross(cur), 1, hashA())
	testing.SetHeight(87401)
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	expectAbort(t, "deal is already closed", func() {
		Refund(cross(cur), 1)
	})
}

// ------------------------------------------------------------------- Render

func TestRender_Home(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	out := Render("/")
	if !strings.Contains(out, "# Countersign") {
		t.Fatalf("home page missing title:\n%s", out)
	}
	if !strings.Contains(out, "No deals yet") {
		t.Fatalf("empty home page should say no deals yet:\n%s", out)
	}
	openTestDeal(cur, t)
	out = Render("/")
	if !strings.Contains(out, "| [1](/deal/1) | 120 GNOT | Awaiting | g1wdj… | 87400 |") {
		t.Fatalf("home page missing deal row:\n%s", out)
	}
}

func TestRender_DealPage(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	out := Render("/deal/1")
	if !strings.Contains(out, "# Deal 1") {
		t.Fatalf("deal page missing title:\n%s", out)
	}
	if !strings.Contains(out, "**Status:** Awaiting") {
		t.Fatalf("deal page missing Awaiting status:\n%s", out)
	}
	if !strings.Contains(out, hashA()) {
		t.Fatalf("deal page missing buyer hash:\n%s", out)
	}
	if !strings.Contains(out, "not submitted") {
		t.Fatalf("deal page should say the seller document was not submitted:\n%s", out)
	}
	if !strings.Contains(out, "Not possible until both documents are present and identical.") {
		t.Fatalf("deal page missing release note:\n%s", out)
	}
	if !strings.Contains(out, "[Back to all deals](/)") {
		t.Fatalf("deal page missing back link:\n%s", out)
	}
}

func TestRender_UnknownPath(t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	for _, path := range []string{"/nope", "/deal/abc", "/deal/99"} {
		out := Render(path)
		if !strings.Contains(out, "Not found") {
			t.Fatalf("Render(%q) should say Not found:\n%s", path, out)
		}
	}
}

func TestRender_AwaitingDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	out := Render("/deal/1")
	if !strings.Contains(out, "**Status:** Awaiting") {
		t.Fatalf("awaiting deal page wrong:\n%s", out)
	}
}

func TestRender_RefusedDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	openTestDeal(cur, t)
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	if got := Release(cross(cur), 1, hashWithDiff(28, "b")); got != "hashes differ at byte 28" {
		t.Fatalf("Release returned %q, want %q", got, "hashes differ at byte 28")
	}
	out := Render("/deal/1")
	if !strings.Contains(out, "**Status:** Refused at byte 28") {
		t.Fatalf("refused deal page missing refused status:\n%s", out)
	}
	if !strings.Contains(out, "**Refused.** The documents differ at byte 28.") {
		t.Fatalf("refused deal page missing refusal text:\n%s", out)
	}
}

func TestRender_ReleasedDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	Release(cross(cur), 1, hashA())
	out := Render("/deal/1")
	if !strings.Contains(out, "**Status:** Released") {
		t.Fatalf("released deal page missing released status:\n%s", out)
	}
	if !strings.Contains(out, "**Released.** Paid 120 GNOT") {
		t.Fatalf("released deal page missing settlement text:\n%s", out)
	}
	if !strings.Contains(out, "at height 1000") {
		t.Fatalf("released deal page missing release height:\n%s", out)
	}
}

func TestRender_RefundedDeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	fundRealm()
	openTestDeal(cur, t)
	testing.SetHeight(87401)
	Refund(cross(cur), 1)
	out := Render("/deal/1")
	if !strings.Contains(out, "**Status:** Refunded") {
		t.Fatalf("refunded deal page missing refunded status:\n%s", out)
	}
	if !strings.Contains(out, "**Refunded.** Returned 120 GNOT to the buyer.") {
		t.Fatalf("refunded deal page missing refund text:\n%s", out)
	}
}
