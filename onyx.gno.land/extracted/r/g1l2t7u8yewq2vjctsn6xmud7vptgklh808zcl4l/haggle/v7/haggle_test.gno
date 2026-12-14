package haggle

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
)

var (
	seller = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	buyer  = address("g14ch5q26mhx3jk5cxl88t278nper264ces4m8nt")
)

// pkgPath is this realm's path, read from the package so the tests pass
// unchanged at the testnet path (.../haggle/v7) and the mainnet path (.../haggle).
func pkgPath() string { return "gno.land" + realmWeb }

func reset() {
	listings = nil
	openCount, dealCount, talkCount, tradeVolume = 0, 0, 0, 0
	bestCut, bestCutID, fastRounds, fastID, bigPrice, bigID = 0, 0, 0, 0, 0, 0
	recent = nil
	sellerWins = [5]int{}
	buyerWins = [5]int{}
}

// fund attaches n ugnot to the next call, as gnokey -send would, and puts
// the coins in the realm's address (the chain does that before the call).
// testing.SetRealm must be called in the test body itself, not in a helper.
func fund(n int64) {
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", n)))
	testing.IssueCoins(chain.PackageAddress(pkgPath()), chain.NewCoins(chain.NewCoin("ugnot", n)))
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// mustPanic checks that f aborts. revive catches aborts that cross realms.
func mustPanic(t *testing.T, name string, f func()) {
	if ex := revive(f); ex == nil {
		t.Errorf("%s: expected an abort", name)
	}
}

// mustPanicHere checks that f panics without leaving this realm
// (for non-crossing functions like VerifyLog).
func mustPanicHere(t *testing.T, name string, f func()) {
	defer func() {
		if recover() == nil {
			t.Errorf("%s: expected a panic", name)
		}
	}()
	f()
}

func mustContain(t *testing.T, page string, parts ...string) {
	for _, p := range parts {
		if !strings.Contains(page, p) {
			t.Fatalf("page is missing %q:\n%s", p, page)
		}
	}
}

func TestDealPaysSellerAndChange(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := ListItem(cross(cur), "Old guitar", 700, 1000, 50, "steady")
	if id != 1 {
		t.Fatalf("want id 1, got %d", id)
	}
	sellerBefore, buyerBefore := balance(seller), balance(buyer)

	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(900)
	res := Haggle(cross(cur), 1, 500, 100, "steady")
	// round 4: ask 850, bid 800 ; round 5: ask 800, bid 900 -> deal at 850
	if res != "deal at 850 ugnot in round 5, change 50 ugnot, log hash "+listings[0].Talks[0].LogHash {
		t.Fatalf("unexpected result %q", res)
	}
	l, tk := listings[0], listings[0].Talks[0]
	if tk.Price != 850 || l.Status != Sold || len(tk.Rounds) != 5 {
		t.Fatalf("want 850 sold in 5 rounds, got %d %s\n%v", tk.Price, l.Status, tk.Rounds)
	}
	if balance(seller)-sellerBefore != 850 || balance(buyer)-buyerBefore != 50 {
		t.Fatalf("seller should get 850 and buyer 50 change, got %d and %d",
			balance(seller)-sellerBefore, balance(buyer)-buyerBefore)
	}
	if !VerifyLog(1, 1) {
		t.Fatalf("log should verify")
	}
	mustContain(t, Render(""), "**1** listings, **0** open, **1** negotiations, **1** deals, **850** ugnot traded",
		"## Recent deals", "| Old guitar | 850 | 5 | Sam the Steady | Sam the Steady |")
	mustContain(t, Render("1"), "deal at **850 ugnot** in round 5", "buyer got 50 ugnot change",
		"| 5 | 800 | 900 | met |", "| 1 | 1000 | 500 | 500 |", "VerifyLog(1, 1)")
	if strings.Contains(Render("1"), "## Haggle for it") {
		t.Fatalf("sold listing should not offer haggle links")
	}
	// sold listings take no more haggles and can't be cancelled
	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(900)
	mustPanic(t, "haggle sold", func() { Haggle(cross(cur), 1, 500, 100, "steady") })
	testing.SetRealm(testing.NewUserRealm(seller))
	mustPanic(t, "cancel sold", func() { Cancel(cross(cur), 1) })
}

func TestNoDealRefundsEverything(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Rare card", 2000, 3000, 100, "steady")
	sellerBefore, buyerBefore := balance(seller), balance(buyer)

	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(1500)
	res := Haggle(cross(cur), 1, 1000, 100, "steady")
	if !strings.HasPrefix(res, "no deal, full refund of 1500 ugnot") {
		t.Fatalf("expected no deal, got %q", res)
	}
	if balance(buyer)-buyerBefore != 1500 || balance(seller) != sellerBefore {
		t.Fatalf("buyer should get all 1500 back and seller nothing")
	}
	tk := listings[0].Talks[0]
	if tk.Deal || len(tk.Asks) != maxRounds || len(tk.Rounds) != maxRounds+1 {
		t.Fatalf("expected %d rounds and a no-deal line, got %v", maxRounds, tk.Rounds)
	}
	if listings[0].Status != Open || openCount != 1 || dealCount != 0 {
		t.Fatalf("listing should stay open")
	}
	if !VerifyLog(1, 1) {
		t.Fatalf("no-deal log should verify")
	}
	mustContain(t, Render("1"), "no deal after 10 rounds, buyer refunded 1500 ugnot", "## Haggle for it")
	mustContain(t, Render(""), "No deals yet")
}

func TestRenderEmptyHome(t *testing.T) {
	reset()
	if !strings.HasPrefix(realmWeb, "/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle") {
		t.Fatalf("realm web path not set from the chain: %q", realmWeb)
	}
	home := Render("")
	mustContain(t, home, "# Haggle", "## Try it in 3 steps", "## Meet the agents", "Mo the Mirror", "Cleo the Closer",
		"No listings yet", realmWeb+"$help&func=ListItem&item=Old%20bike")
	mustContain(t, Render("7"), "# Not found")
	mustContain(t, Render("abc"), "# Not found")
	mustContain(t, Render("page/2"), "# Not found")
}

func TestCancel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Old lamp", 100, 200, 10, "steady")
	testing.SetRealm(testing.NewUserRealm(buyer))
	mustPanic(t, "cancel by buyer", func() { Cancel(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(seller))
	Cancel(cross(cur), 1)
	if listings[0].Status != Cancelled || openCount != 0 {
		t.Fatalf("listing should be cancelled")
	}
	mustPanic(t, "cancel twice", func() { Cancel(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(150)
	mustPanic(t, "haggle cancelled", func() { Haggle(cross(cur), 1, 100, 10, "steady") })
	mustContain(t, Render(""), "| Old lamp | cancelled |")
	if strings.Contains(Render("1"), "## Haggle for it") {
		t.Fatalf("cancelled listing should not offer haggle links")
	}
}

func TestBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	mustPanic(t, "markdown in name", func() { ListItem(cross(cur), "bike | [x](y)", 100, 200, 10, "steady") })
	mustPanic(t, "newline in name", func() { ListItem(cross(cur), "bike\n# hi", 100, 200, 10, "steady") })
	mustPanic(t, "empty name", func() { ListItem(cross(cur), "   ", 100, 200, 10, "steady") })
	mustPanic(t, "long name", func() { ListItem(cross(cur), strings.Repeat("a", 81), 100, 200, 10, "steady") })
	mustPanic(t, "zero floor", func() { ListItem(cross(cur), "bike", 0, 200, 10, "steady") })
	mustPanic(t, "zero step", func() { ListItem(cross(cur), "bike", 100, 200, 0, "steady") })
	mustPanic(t, "huge step", func() { ListItem(cross(cur), "bike", 100, 200, 9_000_000_000_000_000_000, "steady") })
	mustPanic(t, "huge ask", func() { ListItem(cross(cur), "bike", 100, maxAmount+1, 10, "steady") })
	mustPanic(t, "ask below floor", func() { ListItem(cross(cur), "bike", 300, 200, 10, "steady") })
	mustPanic(t, "bad style", func() { ListItem(cross(cur), "bike", 100, 200, 10, "sneaky") })
	if len(listings) != 0 {
		t.Fatalf("bad listings must not be stored")
	}
	ListItem(cross(cur), "  Old bike  ", 100, 200, 10, "steady")
	if listings[0].Item != "Old bike" {
		t.Fatalf("name should be trimmed, got %q", listings[0].Item)
	}
	mustPanic(t, "self haggle", func() {
		fund(150)
		Haggle(cross(cur), 1, 100, 10, "steady")
	})
	testing.SetRealm(testing.NewUserRealm(buyer))
	mustPanic(t, "no coins", func() {
		testing.SetOriginSend(chain.Coins{})
		Haggle(cross(cur), 1, 100, 10, "steady")
	})
	mustPanic(t, "wrong denom", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 150)))
		Haggle(cross(cur), 1, 100, 10, "steady")
	})
	mustPanic(t, "two denoms", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 150), chain.NewCoin("foo", 1)))
		Haggle(cross(cur), 1, 100, 10, "steady")
	})
	mustPanic(t, "wrong listing", func() {
		fund(150)
		Haggle(cross(cur), 9, 100, 10, "steady")
	})
	mustPanic(t, "bid above ceiling", func() {
		fund(150)
		Haggle(cross(cur), 1, 200, 10, "steady")
	})
	mustPanic(t, "zero bid step", func() {
		fund(150)
		Haggle(cross(cur), 1, 100, 0, "steady")
	})
	mustPanic(t, "huge ceiling", func() {
		fund(maxAmount + 1)
		Haggle(cross(cur), 1, 100, 10, "steady")
	})
	mustPanic(t, "bad buyer style", func() {
		fund(150)
		Haggle(cross(cur), 1, 100, 10, "greedy")
	})
	mustPanicHere(t, "verify missing talk", func() { VerifyLog(1, 1) })
	mustPanicHere(t, "verify missing listing", func() { VerifyLog(5, 1) })
	if len(listings[0].Talks) != 0 || talkCount != 0 {
		t.Fatalf("failed haggles must leave no trace")
	}
}

func TestPagingAndTryCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	for i := 0; i < 25; i++ {
		ListItem(cross(cur), "Item "+strconv.Itoa(i+1), 2000, 3000, 100, "steady")
	}
	home := Render("")
	mustContain(t, home, "**25** listings, **25** open", "Item 25", "Older listings")
	if strings.Contains(home, "| Item 5 |") {
		t.Fatalf("home should show only the newest 20:\n%s", home)
	}
	mustContain(t, Render("page/2"), "| Item 5 |", "| Item 1 |")
	if strings.Contains(Render("page/2"), "Item 6 |") {
		t.Fatalf("page 2 should hold items 1-5 only")
	}
	// many buyers haggle (and fail) on listing 1
	for i := 0; i < 8; i++ {
		testing.SetRealm(testing.NewUserRealm(address("g1" + strings.Repeat(string(rune('a'+i)), 38))))
		fund(1500)
		Haggle(cross(cur), 1, 1000, 100, "steady")
	}
	page := Render("1")
	mustContain(t, page, "3 older negotiations not shown", "### Negotiation 8:", "### Negotiation 4:")
	if strings.Contains(page, "### Negotiation 3:") {
		t.Fatalf("bad listing paging:\n%s", page)
	}
	// one buyer gets maxTries attempts per listing, then is stopped
	for i := 0; i < maxTries; i++ {
		testing.SetRealm(testing.NewUserRealm(buyer))
		fund(1500)
		Haggle(cross(cur), 3, 1000, 100, "steady")
	}
	mustPanic(t, "try cap", func() {
		fund(1500)
		Haggle(cross(cur), 3, 1000, 100, "steady")
	})
	// that buyer can still haggle on a different listing
	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(2500)
	if res := Haggle(cross(cur), 4, 2000, 100, "steady"); !strings.HasPrefix(res, "deal at ") {
		t.Fatalf("other listing should still work, got %q", res)
	}
	testing.SetRealm(testing.NewUserRealm(seller))
	Cancel(cross(cur), 2)
	mustContain(t, Render(""), "**23** open", "**12** negotiations")
}

func TestTalkCapPerListing(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Popular hat", 2000, 3000, 100, "stubborn")
	// fill the listing to maxTalks with refunded no-deals (stubborn floor is out of reach)
	for i := 0; i < maxTalks; i++ {
		b := address("g1" + strings.Repeat("q", 30) + strconv.Itoa(10000000+i))
		testing.SetRealm(testing.NewUserRealm(b))
		fund(100)
		Haggle(cross(cur), 1, 50, 1, "steady")
	}
	testing.SetRealm(testing.NewUserRealm(buyer))
	mustPanic(t, "talk cap", func() {
		fund(100)
		Haggle(cross(cur), 1, 50, 1, "steady")
	})
}

func TestPersonalities(cur realm, t *testing.T) {
	// opening ask 1200, step 100, floor 800 ; opening bid 600, step 100, ceiling 1000
	cases := []struct{ sellerStyle, buyerStyle string }{
		{"steady", "steady"},
		{"stubborn", "eager"},
		{"eager", "steady"},
		{"mirror", "steady"},
		{"steady", "mirror"},
		{"mirror", "mirror"},
		{"closer", "steady"},
		{"stubborn", "mirror"},
		{"closer", "eager"},
	}
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	for i, c := range cases {
		ListItem(cross(cur), "Old bike "+strconv.Itoa(i+1), 800, 1200, 100, c.sellerStyle)
	}
	for i, c := range cases {
		testing.SetRealm(testing.NewUserRealm(buyer))
		fund(1000)
		Haggle(cross(cur), i+1, 600, 100, c.buyerStyle)
		tk := listings[i].Talks[0]
		if !VerifyLog(i+1, 1) {
			t.Fatalf("case %d: log should verify", i+1)
		}
		for r := range tk.Asks {
			if tk.Asks[r] < 800 || tk.Bids[r] > 1000 || (r > 0 && (tk.Asks[r] > tk.Asks[r-1] || tk.Bids[r] < tk.Bids[r-1])) {
				t.Fatalf("case %d: agents broke their limits or went backwards: %v", i+1, tk.Rounds)
			}
		}
		if tk.Deal && (tk.Price < 800 || tk.Price > 1000) {
			t.Fatalf("case %d: price %d outside the limits", i+1, tk.Price)
		}
	}
	check := func(n int, deal bool, price int64, rounds int) {
		tk := listings[n-1].Talks[0]
		if tk.Deal != deal || tk.Price != price || len(tk.Asks) != rounds {
			t.Fatalf("case %d: want deal=%v price %d in %d rounds, got deal=%v %d in %d\n%v",
				n, deal, price, rounds, tk.Deal, tk.Price, len(tk.Asks), tk.Rounds)
		}
	}
	check(1, true, 900, 4)  // 1100/700, 1000/800, 900/900
	check(2, true, 1000, 4) // Grum holds 1200 while Pip runs to its 1000 ceiling; 1000/1000
	check(3, true, 800, 3)  // Pip sells fast: 1000/700, 800/800 (floor)
	check(4, true, 900, 4)  // Mo opens with one step, then copies the buyer's 100 a round
	check(5, true, 900, 4)  // and the other way round
	check(6, true, 900, 4)  // two mirrors walk together
	check(7, true, 950, 7)  // Cleo holds 1200 for six rounds, drops to 900 in round 7; bid 1000 -> 950
	check(8, true, 850, 5)  // Mo stalls while Grum holds, then copies Grum's 200 drop: 800/900 -> 850
	check(9, true, 950, 7)  // Pip hits 1000 in round 3 and waits; Cleo drops to 900 in round 7 -> 950

	// leaderboard and board
	home := Render("")
	mustContain(t, home, "| `mirror` | Mo the Mirror |", "| `closer` | Cleo the Closer |", "Quickest handshake")
	mustContain(t, Render("7"), "Cleo the Closer vs Sam the Steady")
	mustContain(t, Render("8"), "Grum the Stubborn vs Mo the Mirror", "| 2 | 1200 | 700 | 500 |", "| 3 | 1200 | 700 | 500 |")
}

func TestPriceNeverAboveOpeningAsk(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Teapot", 500, 1000, 100, "steady")
	// buyer opens above the ask; the old midpoint rule would charge 1500
	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(2000)
	before := balance(buyer)
	Haggle(cross(cur), 1, 2000, 100, "eager")
	tk := listings[0].Talks[0]
	if tk.Price != 1000 || len(tk.Rounds) != 1 {
		t.Fatalf("want deal at the 1000 opening ask in round 1, got %d\n%v", tk.Price, tk.Rounds)
	}
	if balance(buyer)-before != 1000 {
		t.Fatalf("buyer should get 1000 change")
	}
	mustContain(t, Render(""), "0% below the opening ask", "Quickest handshake: listing [#1]", "1 rounds")
}

func TestBoardAndRecentDeals(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	for i := 0; i < 7; i++ {
		// later listings open higher, so later deals are bigger
		ListItem(cross(cur), "Mug "+strconv.Itoa(i+1), 800, int64(1200+20*i), 100, "steady")
	}
	for i := 0; i < 7; i++ {
		testing.SetRealm(testing.NewUserRealm(buyer))
		fund(1500)
		Haggle(cross(cur), i+1, 600, 100, "steady")
	}
	if dealCount != 7 || len(recent) != showRecent || recent[0] != 3 || recent[4] != 7 {
		t.Fatalf("recent deals should keep the newest 5, got %v", recent)
	}
	if bigID != 7 || sellerWins[0] != 7 || buyerWins[0] != 7 {
		t.Fatalf("bad board: big %d, wins %v %v", bigID, sellerWins, buyerWins)
	}
	home := Render("")
	mustContain(t, home, "| Mug 7 |", "| `steady` | Sam the Steady | one step every round | 7 | 7 |")
	deals := home[strings.Index(home, "## Recent deals"):]
	if strings.Contains(deals, "| Mug 2 |") || !strings.Contains(deals, "| Mug 3 |") {
		t.Fatalf("recent deals should list mugs 3-7 only:\n%s", deals)
	}
}

func TestHaggleLinks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Old bike", 800, 1200, 100, "closer")
	page := Render("1")
	mustContain(t, page,
		realmWeb+"$help&func=Haggle&id=1&openingBid=600&bidStep=100&style=mirror&.send=1200ugnot",
		"[Haggle with Cleo the Closer]",
		"$help&func=Cancel&id=1",
		"The floor is not shown here")
	if strings.Contains(page, "800") {
		t.Fatalf("listing page must not print the floor:\n%s", page)
	}
}

func TestVerifyLogDetectsTampering(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Old bike", 800, 1200, 100, "steady")
	testing.SetRealm(testing.NewUserRealm(buyer))
	fund(1000)
	Haggle(cross(cur), 1, 600, 100, "steady")
	tk := listings[0].Talks[0]
	if !VerifyLog(1, 1) {
		t.Fatalf("honest log should verify")
	}
	// a changed price, round line or hash must all fail the replay
	tk.Price = 950
	if VerifyLog(1, 1) {
		t.Fatalf("changed price should fail")
	}
	tk.Price = 900
	old := tk.Rounds[0]
	tk.Rounds[0] = "round 1: ask 1200, bid 650"
	if VerifyLog(1, 1) {
		t.Fatalf("changed round should fail")
	}
	tk.Rounds[0] = old
	tk.LogHash = strings.Repeat("0", 64)
	if VerifyLog(1, 1) {
		t.Fatalf("changed hash should fail")
	}
}

func TestDeterministicHash(cur realm, t *testing.T) {
	// v4-v6 demo: steady seller 800/1200/100, steady buyer 600/100, ceiling 1000,
	// listing 1, same buyer key -> the same log hash as on the live testnet.
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Old bike", 800, 1200, 100, "steady")
	testing.SetRealm(testing.NewUserRealm(address("g1hs02j2cnpwael33v0yhseh9af7tvsvdddv76pc")))
	fund(1000)
	Haggle(cross(cur), 1, 600, 100, "steady")
	if h := listings[0].Talks[0].LogHash; h != "591225268c5a3d6e503197d9918f8d37e7dbb8d4c8bc3671fd46c1d7e7e7bd7f" {
		t.Fatalf("hash changed: %s", h)
	}
}
