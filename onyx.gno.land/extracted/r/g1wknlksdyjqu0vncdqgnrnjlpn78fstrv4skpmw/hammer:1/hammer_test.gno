package hammer

import "testing"

// Addresses used only to stand in for distinct bidders. testing.SetRealm makes
// unsafe.CurrentRealm() report them, so the realm's own ownership checks are
// exercised for real, not bypassed. NOTE: SetRealm applies to the *frame* that
// calls it, so every helper below calls it itself — a separate `as(who)` helper
// would have its override dropped when it returns.
const (
	aSeller = "g1wknlksdyjqu0vncdqgnrnjlpn78fstrv4skpmw"
	aAlice  = "g1mmyw2h9ngeuv2py8u807dxmk5c9ftygxuq3hsh"
	aBob    = "g1kcdd3n0d472g2p5l8svyg9t0wq6h5857nq992f"
	aCarol  = "g1d598tyfatprdstalqutk62cnzpm3thvyy9mypg"
	aDave   = "g1w4qqmxdk59xsh3x5hnp2z78s4ymyva8pnenfem"
)

func reset() {
	lots = nil
	seals = nil
	opens = nil
	closed = nil
	settled = nil
	winner = nil
	price = nil
}

func as(who string) { testing.SetRealm(testing.NewUserRealm(address(who))) }

func expectPanic(t *testing.T, what string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s did not panic", what)
		}
	}()
	f()
}

// newLot opens a lot as the seller and returns its id.
func newLot(cur realm, reserve int64) int {
	testing.SetRealm(testing.NewUserRealm(address(aSeller)))
	return Consign(cur, "a hand plane", reserve)
}

func consignAs(cur realm, who, title string, reserve int64) int {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	return Consign(cur, title, reserve)
}

func closeAs(cur realm, id int, who string) {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	Close(cur, id)
}

func settleAs(cur realm, id int, who string) {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	Settle(cur, id)
}

// bid is the bidder-side half of the flow: seal a commitment.
func bid(cur realm, id int, who, nonce string, amount int64) {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	Commit(cur, id, CommitOf(nonce, amount))
}

func reveal(cur realm, id int, who, nonce string, amount int64) {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	Reveal(cur, id, nonce, amount)
}

// TestCommitmentHidesAmountAndIsBinding: what state holds before the reveal must
// not be the amount, and the same (nonce, amount) must be the only accepted
// opening. A commitment that is a plain decimal, or that ignores the amount,
// fails here.
func TestCommitmentHidesAmountAndIsBinding(cur realm, t *testing.T) {
	reset()
	c1 := CommitOf("nonce-a", 12345)
	if len(c1) != 64 {
		t.Fatalf("commitment length = %d, want 64 hex chars", len(c1))
	}
	if c1 == "12345" {
		t.Fatal("commitment is the plain amount")
	}
	c2 := CommitOf("nonce-a", 12346)
	if c1 == c2 {
		t.Fatal("two different amounts share one commitment")
	}
	c3 := CommitOf("nonce-b", 12345)
	if c1 == c3 {
		t.Fatal("two different nonces share one commitment")
	}
	// the encoding is injective, not merely "different for different inputs":
	// see TestCommitmentIsInjectiveAcrossTrickyPairs for the systematic check.
	id := newLot(cur, 10)
	bid(cur, id, aAlice, "nonce-a", 12345)
	if SealCount(id) != 1 {
		t.Fatalf("sealed bids = %d, want 1", SealCount(id))
	}
	if SealOf(id, 0) != c1 {
		t.Fatalf("stored commitment = %s, want %s", SealOf(id, 0), c1)
	}
	if SealOf(id, 0) == "12345" {
		t.Fatal("the amount is readable from state before the reveal")
	}
}

// TestRevealBeforeCloseRejected: if the contract accepts a reveal while bidding
// is still open, the amount becomes public and the last bidder adds one unit.
func TestRevealBeforeCloseRejected(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 0)
	bid(cur, id, aAlice, "n1", 500)
	expectPanic(t, "reveal before close", func() { reveal(cur, id, aAlice, "n1", 500) })
	if RevealCount(id) != 0 {
		t.Fatalf("revealed bids = %d after a rejected reveal, want 0", RevealCount(id))
	}
	closeAs(cur, id, aSeller)
	if !IsClosed(id) {
		t.Fatal("lot not closed")
	}
	reveal(cur, id, aAlice, "n1", 500)
	if RevealCount(id) != 1 || BidOf(id, 0) != 500 {
		t.Fatalf("reveal after close not recorded: count=%d amount=%d",
			RevealCount(id), BidOf(id, 0))
	}
}

// TestRevealMustMatchCommitment: a reveal that does not reproduce the commitment
// byte for byte is rejected, and it must leave state untouched — a bidder must
// not be able to open at a different amount than the one they sealed.
func TestRevealMustMatchCommitment(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 0)
	bid(cur, id, aAlice, "n1", 500)
	bid(cur, id, aBob, "n2", 300)
	closeAs(cur, id, aSeller)
	expectPanic(t, "reveal with the wrong amount", func() { reveal(cur, id, aAlice, "n1", 501) })
	expectPanic(t, "reveal with the wrong nonce", func() { reveal(cur, id, aAlice, "nX", 500) })
	if RevealCount(id) != 0 {
		t.Fatalf("a mismatched reveal was recorded: %d", RevealCount(id))
	}
	reveal(cur, id, aAlice, "n1", 500)
	expectPanic(t, "second reveal from the same address", func() { reveal(cur, id, aAlice, "n1", 500) })
	expectPanic(t, "reveal from an address that never committed",
		func() { reveal(cur, id, aDave, "n4", 900) })
	if RevealCount(id) != 1 {
		t.Fatalf("revealed bids = %d, want 1", RevealCount(id))
	}
}

// TestSecondPriceSettlement: the winner pays the runner-up's bid plus one, not
// their own bid. First-price settlement and any "pay your bid" variant fail.
func TestSecondPriceSettlement(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 50)
	bid(cur, id, aAlice, "na", 100)
	bid(cur, id, aBob, "nb", 70)
	bid(cur, id, aCarol, "nc", 40)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 100)
	reveal(cur, id, aBob, "nb", 70)
	reveal(cur, id, aCarol, "nc", 40)
	settleAs(cur, id, aDave)
	if WinnerOf(id) != aAlice {
		t.Fatalf("winner = %s, want the highest revealed bidder %s", WinnerOf(id), aAlice)
	}
	if PriceOf(id) != 71 {
		t.Fatalf("price = %d, want runner-up 70 + 1 = 71", PriceOf(id))
	}
	if PriceOf(id) == 100 {
		t.Fatal("winner paid their own bid: this is a first-price auction")
	}
}

// TestReserveRaisesThePrice: the reserve is a floor on the settlement price, and
// a lot whose best revealed bid is under the reserve passes in.
func TestReserveRaisesThePrice(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 90)
	bid(cur, id, aAlice, "na", 100)
	bid(cur, id, aBob, "nb", 70)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 100)
	reveal(cur, id, aBob, "nb", 70)
	settleAs(cur, id, aDave)
	if WinnerOf(id) != aAlice || PriceOf(id) != 90 {
		t.Fatalf("winner=%s price=%d, want alice at the reserve 90", WinnerOf(id), PriceOf(id))
	}

	reset()
	id = newLot(cur, 200)
	bid(cur, id, aAlice, "na", 100)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 100)
	settleAs(cur, id, aDave)
	if WinnerOf(id) != "" || PriceOf(id) != 0 {
		t.Fatalf("a bid under the reserve sold: winner=%s price=%d", WinnerOf(id), PriceOf(id))
	}
	if !IsSettled(id) {
		t.Fatal("a passed-in lot is not settled")
	}
}

// TestSingleBidPaysReserve: with one revealed bid there is no runner-up, so the
// price is the reserve — not the bid, and not zero.
func TestSingleBidPaysReserve(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 25)
	bid(cur, id, aAlice, "na", 400)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 400)
	settleAs(cur, id, aDave)
	if WinnerOf(id) != aAlice || PriceOf(id) != 25 {
		t.Fatalf("winner=%s price=%d, want alice at reserve 25", WinnerOf(id), PriceOf(id))
	}
}

// TestTieCannotBidWinnerUp: when the top two bids are equal the second-price
// rule would price the lot above the winning bid; the price is clamped to it.
func TestTieCannotBidWinnerUp(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 10)
	bid(cur, id, aAlice, "na", 100)
	bid(cur, id, aBob, "nb", 100)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 100)
	reveal(cur, id, aBob, "nb", 100)
	settleAs(cur, id, aDave)
	if PriceOf(id) != 100 {
		t.Fatalf("tie price = %d, want 100 (never above the winning bid)", PriceOf(id))
	}
	if WinnerOf(id) != aAlice {
		t.Fatalf("tie winner = %s, want the first revealer", WinnerOf(id))
	}
}

// TestUnrevealedBidNeitherWinsNorSetsPrice: settlement reads only revealed bids,
// so a bidder who never opens cannot win and cannot push the price up.
func TestUnrevealedBidNeitherWinsNorSetsPrice(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 30)
	bid(cur, id, aAlice, "na", 100)
	bid(cur, id, aBob, "nb", 200) // never revealed
	bid(cur, id, aCarol, "nc", 60)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 100)
	reveal(cur, id, aCarol, "nc", 60)
	settleAs(cur, id, aDave)
	if WinnerOf(id) != aAlice {
		t.Fatalf("winner = %s, want alice (the unrevealed 200 must not win)", WinnerOf(id))
	}
	if PriceOf(id) != 61 {
		t.Fatalf("price = %d, want 60+1=61 (the unrevealed 200 must not set the price)", PriceOf(id))
	}
}

// TestOutcomeIndependentOfRevealOrder: settlement is computed from the revealed
// set, so the order the bids arrive in cannot change winner or price.
func TestOutcomeIndependentOfRevealOrder(cur realm, t *testing.T) {
	amounts := []int64{100, 70, 40}
	names := []string{aAlice, aBob, aCarol}
	nonces := []string{"na", "nb", "nc"}
	perms := [][3]int{{0, 1, 2}, {0, 2, 1}, {1, 0, 2}, {1, 2, 0}, {2, 0, 1}, {2, 1, 0}}
	gotW, gotP := "", int64(-1)
	for k := 0; k < len(perms); k++ {
		reset()
		id := newLot(cur, 10)
		for j := 0; j < 3; j++ {
			bid(cur, id, names[j], nonces[j], amounts[j])
		}
		closeAs(cur, id, aSeller)
		for j := 0; j < 3; j++ {
			p := perms[k][j]
			reveal(cur, id, names[p], nonces[p], amounts[p])
		}
		settleAs(cur, id, aDave)
		if k == 0 {
			gotW, gotP = WinnerOf(id), PriceOf(id)
			continue
		}
		if WinnerOf(id) != gotW || PriceOf(id) != gotP {
			t.Fatalf("perm %v gave winner=%s price=%d, want %s at %d",
				perms[k], WinnerOf(id), PriceOf(id), gotW, gotP)
		}
	}
	if gotW != aAlice || gotP != 71 {
		t.Fatalf("baseline winner=%s price=%d, want alice at 71", gotW, gotP)
	}
}

// TestAccessRules: closing is the seller's act, one commitment per address, and
// nothing may be written to a lot after settlement.
func TestAccessRules(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 0)
	expectPanic(t, "consign with an empty title", func() {
		consignAs(cur, aSeller, "", 5)
	})
	expectPanic(t, "consign with a negative reserve", func() {
		consignAs(cur, aSeller, "x", -1)
	})
	bid(cur, id, aAlice, "na", 10)
	expectPanic(t, "a second commitment from the same address", func() { bid(cur, id, aAlice, "nb", 20) })
	expectPanic(t, "close by a non-seller", func() { closeAs(cur, id, aBob) })
	if IsClosed(id) {
		t.Fatal("a non-seller closed the lot")
	}
	closeAs(cur, id, aSeller)
	expectPanic(t, "a commitment after close", func() { bid(cur, id, aBob, "nb", 20) })
	expectPanic(t, "close twice", func() { closeAs(cur, id, aSeller) })
	reveal(cur, id, aAlice, "na", 10)
	settleAs(cur, id, aDave)
	expectPanic(t, "settle twice", func() { settleAs(cur, id, aDave) })
	expectPanic(t, "a reveal after settlement", func() { reveal(cur, id, aAlice, "na", 10) })
	expectPanic(t, "an unknown lot id", func() { closeAs(cur, 7, aDave) })
	expectPanic(t, "settle before close", func() {
		reset()
		j := newLot(cur, 0)
		settleAs(cur, j, aDave)
	})
	// A negative amount cannot be rejected at commit time (the amount is not in
	// the commitment's cleartext, only its hash is submitted); it is rejected at
	// the reveal, which is the first moment the contract sees the number.
	expectPanic(t, "a negative bid at reveal", func() {
		reset()
		j := newLot(cur, 0)
		bid(cur, j, aAlice, "na", -5)
		closeAs(cur, j, aSeller)
		reveal(cur, j, aAlice, "na", -5)
	})
}

// TestRenderStatesTheFacts: the page a visitor sees must carry the settlement
// facts, and must not claim a winner for a lot that has none.
func TestRenderStatesTheFacts(cur realm, t *testing.T) {
	reset()
	id := newLot(cur, 20)
	bid(cur, id, aAlice, "na", 90)
	bid(cur, id, aBob, "nb", 50)
	closeAs(cur, id, aSeller)
	reveal(cur, id, aAlice, "na", 90)
	reveal(cur, id, aBob, "nb", 50)
	page := Render("")
	if !contains(page, "closed, revealing") {
		t.Fatalf("render does not show the lot state:\n%s", page)
	}
	settleAs(cur, id, aDave)
	page = Render("")
	if !contains(page, "51") {
		t.Fatalf("render does not show the second price 51:\n%s", page)
	}
	one := Render("0")
	if !contains(one, "a hand plane") || !contains(one, "reserve: 20") {
		t.Fatalf("lot page is missing its own facts:\n%s", one)
	}
	if !contains(one, aAlice) {
		t.Fatalf("lot page does not name the winner:\n%s", one)
	}
	reset()
	p2 := newLot(cur, 5)
	closeAs(cur, p2, aSeller)
	settleAs(cur, p2, aSeller)
	empty := Render("0")
	if contains(empty, "winner g1") {
		t.Fatalf("a passed-in lot claims a winner:\n%s", empty)
	}
	if !contains(empty, "passed in") {
		t.Fatalf("a passed-in lot is not labelled:\n%s", empty)
	}
}

// TestCommitmentIsInjectiveAcrossTrickyPairs: no two distinct (nonce, amount)
// pairs may share a commitment. A bare concatenation collides as soon as a nonce
// ends in digits ("a1"+100 vs "a"+1100), and a nonce containing the separator is
// the other obvious way to make the encoding ambiguous — both are in the table.
func TestCommitmentIsInjectiveAcrossTrickyPairs(cur realm, t *testing.T) {
	type pair struct {
		nonce  string
		amount int64
	}
	pairs := []pair{
		{"a", 1100}, {"a1", 100}, {"a", 110}, {"a11", 0}, {"", 1}, {"", 0},
		{"a|1", 0}, {"a", 1}, {"a|", 10}, {"|", 10}, {"x", 999999}, {"x9", 99999},
		{"9", 1}, {"99", 1}, {"1", 99}, {"nonce", 1}, {"nonce1", 0},
	}
	seen := map[string]pair{}
	for _, p := range pairs {
		c := CommitOf(p.nonce, p.amount)
		if prev, dup := seen[c]; dup && (prev.nonce != p.nonce || prev.amount != p.amount) {
			t.Fatalf("collision: (%q,%d) and (%q,%d) share %s",
				prev.nonce, prev.amount, p.nonce, p.amount, c)
		}
		seen[c] = p
	}
	if len(seen) != len(pairs) {
		t.Fatalf("only %d distinct commitments for %d pairs", len(seen), len(pairs))
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
