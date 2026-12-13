package tavern

import (
	"crypto/sha256"
	"strings"
	"testing"

	"chain/runtime"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
)

// chainOf builds a committed chain from a seed byte: anchor s_0 and the
// links s_1..s_N in reveal order (s_{k-1} = sha256(s_k)).
func chainOf(b byte) (string, []string) {
	links := make([][32]byte, BJChainLength+1)
	for i := range links[BJChainLength] {
		links[BJChainLength][i] = b
	}
	for k := BJChainLength; k > 0; k-- {
		links[k-1] = sha256.Sum256(links[k][:])
	}
	out := make([]string, BJChainLength)
	for k := 1; k <= BJChainLength; k++ {
		out[k-1] = fairness.Hex(links[k][:])
	}
	return fairness.Hex(links[0][:]), out
}

func cardOf(linkHex string, handID uint64, player address, clientSeed string) int {
	l, _ := fairness.ParseHex32(linkHex)
	return int(fairness.Derive(l[:], handID, player.String(), clientSeed, 52))
}

// c builds a card from a rank 1..13 (1 = A, 11..13 = J Q K) in spades.
func c(rank int) int { return rank - 1 }

func TestHandValue(t *testing.T) {
	cases := []struct {
		cards []int
		total int
		soft  bool
	}{
		{[]int{c(1), c(13)}, 21, true},
		{[]int{c(1), c(6)}, 17, true},
		{[]int{c(1), c(6), c(10)}, 17, false},
		{[]int{c(1), c(1), c(9)}, 21, true},
		{[]int{c(10), c(6), c(12)}, 26, false},
		{[]int{c(11), c(12)}, 20, false},
		{[]int{c(2) + 13, c(3) + 26}, 5, false}, // suits do not matter
	}
	for i, tc := range cases {
		total, soft := HandValue(tc.cards)
		if total != tc.total || soft != tc.soft {
			t.Fatalf("case %d: got %d/%v, want %d/%v", i, total, soft, tc.total, tc.soft)
		}
	}
	if !isNatural([]int{c(1), c(12)}) || isNatural([]int{c(1), c(5), c(5)}) {
		t.Fatal("natural detection")
	}
	if CardName(c(1)) != "A♠" || CardName(c(10)+13) != "10♥" || CardName(c(13)+39) != "K♣" {
		t.Fatal("card names")
	}
}

func TestDealerDraws(t *testing.T) {
	if !DealerDraws([]int{c(10), c(6)}) {
		t.Fatal("dealer must draw on 16")
	}
	if DealerDraws([]int{c(10), c(7)}) || DealerDraws([]int{c(1), c(6)}) {
		t.Fatal("dealer stands on hard and soft 17")
	}
}

func TestSettlePayouts(t *testing.T) {
	cases := []struct {
		name    string
		p, d    []int
		outcome string
		pay     int64
	}{
		{"win", []int{c(10), c(10)}, []int{c(10), c(9)}, "win", 20},
		{"lose", []int{c(10), c(8)}, []int{c(10), c(9)}, "lose", 0},
		{"push", []int{c(10), c(9)}, []int{c(10), c(9)}, "push", 10},
		{"bust", []int{c(10), c(8), c(5)}, []int{c(10)}, "bust", 0},
		{"dealer bust", []int{c(10), c(2)}, []int{c(10), c(6), c(9)}, "win", 20},
		{"blackjack 3:2", []int{c(1), c(13)}, []int{c(10), c(9)}, "blackjack", 25},
		{"both naturals", []int{c(1), c(13)}, []int{c(1), c(10)}, "push", 10},
		{"dealer natural", []int{c(10), c(5), c(6)}, []int{c(1), c(12)}, "lose", 0},
	}
	for _, tc := range cases {
		resetState()
		bank, reserved = 1000, 40
		h := &Hand{ID: 1, Player: alice, Bet: 10, PCards: tc.p, DCards: tc.d, MaxPayout: 40, Phase: BJDealer}
		getOrCreatePlayer(alice).ActiveHand = 1
		bjActiveCount = 1
		h.settle()
		if h.Outcome != tc.outcome || h.Payout != tc.pay {
			t.Fatalf("%s: got %s/%d, want %s/%d", tc.name, h.Outcome, h.Payout, tc.outcome, tc.pay)
		}
		if reserved != 0 || bank != 1000-tc.pay || getPlayer(alice).Balance != tc.pay {
			t.Fatalf("%s: accounting bank=%d reserved=%d", tc.name, bank, reserved)
		}
		if getPlayer(alice).ActiveHand != 0 || bjActiveCount != 0 {
			t.Fatalf("%s: hand still active", tc.name)
		}
	}
}

// setupTable funds the bank, commits two chains and gives alice chips.
func setupTable(cur realm, t *testing.T) []string {
	resetState()
	a1, l1 := chainOf(1)
	a2, _ := chainOf(2)
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	if next := CommitChains(cross(cur), a1+","+a2); next != 3 {
		t.Fatalf("next chain id %d", next)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	return l1
}

func TestBlackjackFullHand(cur realm, t *testing.T) {
	links := setupTable(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartHand(cross(cur), "alice-bj", 10)
	if id != 1 || bjPoolLen != 1 || getPlayer(alice).Balance != FaucetAmount-10 || reserved != 40 {
		t.Fatal("StartHand accounting")
	}
	if revive(func() { StartHand(cross(cur), "again", 10) }) == nil {
		t.Fatal("one open hand per player")
	}

	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { RevealCards(cross(cur), id, links[1]+","+links[0]+","+links[2]) }) == nil {
		t.Fatal("links out of order must fail")
	}
	if revive(func() { RevealCards(cross(cur), id, links[0]+","+links[1]) }) == nil {
		t.Fatal("too few cards must fail")
	}
	if revive(func() { RevealCards(cross(cur), id, strings.Join(links[:4], ",")) }) == nil {
		t.Fatal("too many cards must fail")
	}
	RevealCards(cross(cur), id, strings.Join(links[:3], ","))
	h := getHand(id)
	want := []int{cardOf(links[0], id, alice, "alice-bj"), cardOf(links[2], id, alice, "alice-bj")}
	if h.PCards[0] != want[0] || h.PCards[1] != want[1] || h.DCards[0] != cardOf(links[1], id, alice, "alice-bj") {
		t.Fatal("cards not derived from the links")
	}
	used := 3

	// Play a simple strategy: hit below 17.
	for h.Phase == BJPlayer {
		testing.SetRealm(testing.NewUserRealm(alice))
		if total, _ := HandValue(h.PCards); total < 17 {
			Hit(cross(cur), id)
			testing.SetRealm(testing.NewUserRealm(house))
			RevealCards(cross(cur), id, links[used])
			used++
		} else {
			Stand(cross(cur), id)
		}
	}
	if h.Phase == BJDealer {
		// The croupier counts the dealer's cards offline, as the realm will.
		dealer := append([]int{}, h.DCards...)
		n := 0
		if isNatural(h.PCards) {
			n = 1
		} else {
			for DealerDraws(dealer) {
				dealer = append(dealer, cardOf(links[used+n], id, alice, "alice-bj"))
				n++
			}
		}
		testing.SetRealm(testing.NewUserRealm(house))
		RevealCards(cross(cur), id, strings.Join(links[used:used+n], ","))
	}
	if h.Phase != BJSettled || h.Outcome == "" {
		t.Fatalf("hand not settled: %s", h.Phase)
	}
	if getPlayer(alice).Balance != FaucetAmount-10+h.Payout || reserved != 0 {
		t.Fatalf("settlement accounting: balance %d payout %d reserved %d", getPlayer(alice).Balance, h.Payout, reserved)
	}
	if getPlayer(alice).ActiveHand != 0 {
		t.Fatal("hand still active")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if StartHand(cross(cur), "second", 5) != 2 {
		t.Fatal("a new hand after settling")
	}
}

func TestBlackjackDouble(cur realm, t *testing.T) {
	setupTable(cur, t)
	// Find a client seed whose first deal leaves the player to act.
	_, links := chainOf(1)
	seed := ""
	for _, s := range []string{"d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7"} {
		if !isNatural([]int{cardOf(links[0], 1, alice, s), cardOf(links[2], 1, alice, s)}) {
			seed = s
			break
		}
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartHand(cross(cur), seed, 10)
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), id, strings.Join(links[:3], ","))
	testing.SetRealm(testing.NewUserRealm(alice))
	Double(cross(cur), id)
	h := getHand(id)
	if h.Bet != 20 || !h.Doubled || getPlayer(alice).Balance != FaucetAmount-20 || h.Phase != BJHit {
		t.Fatal("double accounting")
	}
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), id, links[3])
	if len(h.PCards) != 3 || (h.Phase != BJDealer && h.Phase != BJSettled) {
		t.Fatalf("after the double card: %s", h.Phase)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { Hit(cross(cur), id) }) == nil {
		t.Fatal("no more cards after doubling")
	}
}

func TestBlackjackTimeouts(cur realm, t *testing.T) {
	links := setupTable(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartHand(cross(cur), "slow-house", 10)
	if revive(func() { ClaimBJTimeout(cross(cur), id) }) == nil {
		t.Fatal("claim before the timeout")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if revive(func() { ClaimBJTimeout(cross(cur), id) }) == nil {
		t.Fatal("only the player claims")
	}
	testing.SkipHeights(BJRevealTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { RevealCards(cross(cur), id, strings.Join(links[:3], ",")) }) == nil {
		t.Fatal("reveal after the timeout must fail")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if got := ClaimBJTimeout(cross(cur), id); got != 40 {
		t.Fatalf("timeout pays %d, want 40", got)
	}
	if getPlayer(alice).Balance != FaucetAmount-10+40 || reserved != 0 || getPlayer(alice).ActiveHand != 0 {
		t.Fatal("timeout accounting")
	}
}

func TestBlackjackForceStand(cur realm, t *testing.T) {
	setupTable(cur, t)
	_, links := chainOf(1)
	seed := ""
	for _, s := range []string{"f0", "f1", "f2", "f3", "f4", "f5", "f6", "f7"} {
		if !isNatural([]int{cardOf(links[0], 1, alice, s), cardOf(links[2], 1, alice, s)}) {
			seed = s
			break
		}
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartHand(cross(cur), seed, 10)
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), id, strings.Join(links[:3], ","))
	testing.SetRealm(testing.NewUserRealm(bob))
	if revive(func() { ForceStand(cross(cur), id) }) == nil {
		t.Fatal("force stand before the player timeout")
	}
	if revive(func() { Stand(cross(cur), id) }) == nil {
		t.Fatal("only the player can stand")
	}
	testing.SkipHeights(BJPlayerTimeout + 1)
	ForceStand(cross(cur), id)
	if getHand(id).Phase != BJDealer {
		t.Fatal("force stand must hand over to the dealer")
	}
}

func TestBlackjackValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	if revive(func() { StartHand(cross(cur), "s", 10) }) == nil {
		t.Fatal("no hand without a committed chain")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { CommitChains(cross(cur), strings.Repeat("ab", 32)) }) == nil {
		t.Fatal("only the house commits chains")
	}
	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { CommitChains(cross(cur), "nothex") }) == nil {
		t.Fatal("invalid anchor")
	}
	anchors := make([]string, BJMaxPool+1)
	for i := range anchors {
		anchors[i] = strings.Repeat("ab", 32)
	}
	if revive(func() { CommitChains(cross(cur), strings.Join(anchors, ",")) }) == nil {
		t.Fatal("pool limit")
	}
	a, _ := chainOf(9)
	CommitChains(cross(cur), a)
	testing.SetRealm(testing.NewUserRealm(alice))
	for i, fn := range []func(){
		func() { StartHand(cross(cur), "s", 0) },
		func() { StartHand(cross(cur), "s", BJMaxBet+1) },
		func() { StartHand(cross(cur), "with space", 10) },
		func() { StartHand(cross(cur), "s", 999999) },
	} {
		if revive(fn) == nil {
			t.Fatalf("case %d should fail", i)
		}
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if revive(func() { StartHand(cross(cur), "s", 10) }) == nil {
		t.Fatal("no chips, no hand")
	}
}

// playHandToEnd stands at once and lets the "house" (the test) reveal.
func playHandToEnd(cur realm, t *testing.T, id uint64, links []string) {
	h := getHand(id)
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), id, strings.Join(links[:3], ","))
	used := 3
	if h.Phase == BJPlayer {
		testing.SetRealm(testing.NewUserRealm(h.Player))
		Stand(cross(cur), id)
	}
	if h.Phase == BJDealer {
		dealer := append([]int{}, h.DCards...)
		n := 0
		if isNatural(h.PCards) {
			n = 1
		} else {
			for DealerDraws(dealer) {
				dealer = append(dealer, cardOf(links[used+n], id, h.Player, h.ClientSeed))
				n++
			}
		}
		testing.SetRealm(testing.NewUserRealm(house))
		RevealCards(cross(cur), id, strings.Join(links[used:used+n], ","))
	}
	if h.Phase != BJSettled {
		t.Fatalf("hand %d not settled: %s", id, h.Phase)
	}
}

func TestHandRingAndPoolWrap(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 1000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	var firstObj *Hand
	for i := 0; i < HandSlots+3; i++ {
		// Keep the pool topped up across its ring boundary.
		a, links := chainOf(byte(i + 1))
		testing.SetRealm(testing.NewUserRealm(house))
		CommitChains(cross(cur), a)
		testing.SetRealm(testing.NewUserRealm(alice))
		id := StartHand(cross(cur), "ring", 1)
		if getHand(id).Anchor != a {
			t.Fatalf("hand %d took the wrong chain", id)
		}
		if id == 1 {
			firstObj = getHand(1)
		}
		if id == HandSlots+1 && getHand(id) != firstObj {
			t.Fatal("a hand slot must reuse its Hand object")
		}
		playHandToEnd(cur, t, id, links)
		if getPlayer(alice).Balance < 10 {
			testing.SkipHeights(FaucetCooldown)
			testing.SetRealm(testing.NewUserRealm(alice))
			Faucet(cross(cur))
		}
	}
	if getHand(1) != nil || getHand(uint64(HandSlots+3)) == nil || bjPoolLen != 0 || reserved != 0 {
		t.Fatal("ring state after wrapping")
	}
}

func TestReleaseAbandonedHands(cur realm, t *testing.T) {
	links := setupTable(cur, t)
	// alice: player turn, then abandons the hand. bob: the house never deals.
	_, l1 := chainOf(1)
	seed := ""
	for _, s := range []string{"v0", "v1", "v2", "v3", "v4", "v5"} {
		if !isNatural([]int{cardOf(l1[0], 1, alice, s), cardOf(l1[2], 1, alice, s)}) {
			seed = s
			break
		}
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	StartHand(cross(cur), seed, 10)
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), 1, strings.Join(links[:3], ","))
	testing.SetRealm(testing.NewUserRealm(bob))
	Faucet(cross(cur))
	StartHand(cross(cur), "never-dealt", 10)

	// Stale hands are listed for the croupier once the player timeout passes.
	testing.SkipHeights(BJPlayerTimeout + 1)
	if !strings.Contains(BlackjackJSON(), `"stale":[1]`) {
		t.Fatalf("stale list: %s", BlackjackJSON())
	}

	// Reusing their slots closes them in the players' favour.
	aBefore, bBefore := getPlayer(alice).Balance, getPlayer(bob).Balance
	releaseHand(getHand(1))
	releaseHand(getHand(2))
	if getPlayer(alice).Balance != aBefore+10 || getHand(1).Outcome != "void" {
		t.Fatal("an abandoned hand returns the bet")
	}
	if getPlayer(bob).Balance != bBefore+40 || getHand(2).Outcome != "timeout" {
		t.Fatal("a hand the house never dealt pays the maximum")
	}
	if reserved != 0 || bjActiveCount != 0 || getPlayer(alice).ActiveHand != 0 || getPlayer(bob).ActiveHand != 0 {
		t.Fatal("released hands must free their reserve and seat")
	}
}

func TestBlackjackViews(cur realm, t *testing.T) {
	links := setupTable(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartHand(cross(cur), "views", 10)
	bj := BlackjackJSON()
	for _, want := range []string{`"pool":1`, `"active":1`, `"nextChainId":3`, `"phase":"deal"`, `"clientSeed":"views"`} {
		if !strings.Contains(bj, want) {
			t.Fatalf("BlackjackJSON missing %s: %s", want, bj)
		}
	}
	testing.SetRealm(testing.NewUserRealm(house))
	RevealCards(cross(cur), id, strings.Join(links[:3], ","))
	hj := HandJSON(id)
	if !strings.Contains(hj, links[2]) || !strings.Contains(hj, `"playerCards":[`) {
		t.Fatalf("HandJSON: %s", hj)
	}
	if cj := CroupierJSON(); !strings.HasPrefix(cj, `{"table":{`) || !strings.Contains(cj, `"blackjack":{`) {
		t.Fatalf("CroupierJSON: %s", cj)
	}
	if HandJSON(99) != "null" {
		t.Fatal("unknown hand")
	}
	pj := PlayerHandsJSON(alice)
	if !strings.Contains(pj, `"recent":[{`) {
		t.Fatalf("PlayerHandsJSON: %s", pj)
	}
	page := Render("hand/1")
	if !strings.Contains(page, "Twenty-One · hand #1") || !strings.Contains(page, "✅") {
		t.Fatalf("hand page:\n%s", page)
	}
	_ = runtime.ChainHeight()
}
