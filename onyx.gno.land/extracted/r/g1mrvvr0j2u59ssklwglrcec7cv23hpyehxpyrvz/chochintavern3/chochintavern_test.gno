package chochintavern3

import (
	"strings"
	"testing"

	"chain"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
	dave    = testutils.TestAddress("dave")
	erin    = testutils.TestAddress("erin")
	frank   = testutils.TestAddress("frank")
	grace   = testutils.TestAddress("grace")
	henry   = testutils.TestAddress("henry")
	ivan    = testutils.TestAddress("ivan")
	judy    = testutils.TestAddress("judy")
	ken     = testutils.TestAddress("ken")
)

// mustPanic fails the test unless f aborts. A panic inside a crossing
// function crosses a realm boundary and becomes an abort, which a plain
// recover() cannot catch — uassert.AbortsContains uses the VM's revive
// mechanism instead. An empty substring accepts any abort message.
func mustPanic(cur realm, t *testing.T, what string, f func()) {
	t.Helper()
	uassert.AbortsContains(t, cur, "", f, "expected panic: "+what)
}

func TestSignGuestbook(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	norenBefore := NorenCount()
	logBefore := GuestCount()
	SignGuestbook(cross(cur), "Alice", "First round is on me!", "crimson")
	uassert.Equal(t, norenBefore+1, NorenCount())
	uassert.Equal(t, logBefore+1, GuestCount())
	// First hanging earns the one-time noren points.
	uassert.Equal(t, pointsNoren, PointsOf(alice))

	// The noren shows on the home page and the guestbook page.
	home := Render("")
	if !strings.Contains(home, "Alice") {
		t.Fatalf("home page does not show the new noren:\n%s", home)
	}
	// The home page carries the menu board and the roomy gas cap in
	// its printed commands.
	if !strings.Contains(home, "Tonight's menu") || !strings.Contains(home, "-gas-wanted 10000000") {
		t.Fatalf("home page is missing the menu or the v3 gas cap:\n%s", home)
	}
	book := Render("guestbook")
	if !strings.Contains(book, "Alice") || !strings.Contains(book, "First round is on me!") {
		t.Fatalf("guestbook page does not show the entry:\n%s", book)
	}

	// Re-signing re-dyes the same noren: still one curtain, the log
	// grows, and no second helping of noren points.
	SignGuestbook(cross(cur), "Alice Cooper", "Back again!", "indigo")
	uassert.Equal(t, norenBefore+1, NorenCount())
	uassert.Equal(t, logBefore+2, GuestCount())
	uassert.Equal(t, pointsNoren, PointsOf(alice))
	book = Render("guestbook")
	if !strings.Contains(book, "Alice Cooper") {
		t.Fatalf("guestbook does not show the updated noren name:\n%s", book)
	}

	// A colour off the board is refused.
	mustPanic(cur, t, "unknown colour", func() {
		SignGuestbook(cross(cur), "Alice", "hello?", "polka-dot")
	})
	// A nameless noren is refused.
	mustPanic(cur, t, "empty name", func() {
		SignGuestbook(cross(cur), "  ", "hello?", "gold")
	})
	uassert.Equal(t, norenBefore+1, NorenCount())
	uassert.Equal(t, logBefore+2, GuestCount())
}

func TestDrawFortune(cur realm, t *testing.T) {
	// A height no other test uses, so the day bucket is fresh for bob.
	testing.SetHeight(1_000_000)
	testing.SetRealm(testing.NewUserRealm(bob))

	before := FortuneCount()
	f1 := DrawFortune(cross(cur))
	if f1 == "" {
		t.Fatal("drew an empty fortune")
	}
	uassert.Equal(t, before+1, FortuneCount())

	// Determinism: the fortune is a pure function of (address, day),
	// so recomputing it must yield exactly what was drawn.
	want := fortuneText(fortuneIndex(bob.String(), currentDay()))
	uassert.Equal(t, want, f1)

	// A second draw on the same day is refused, and changes nothing.
	mustPanic(cur, t, "second draw on the same day", func() {
		DrawFortune(cross(cur))
	})
	uassert.Equal(t, before+1, FortuneCount())

	// Another visitor is unaffected by bob's draw.
	testing.SetRealm(testing.NewUserRealm(dave))
	d1 := DrawFortune(cross(cur))
	uassert.Equal(t, fortuneText(fortuneIndex(dave.String(), currentDay())), d1)

	// After a day's worth of blocks, bob may draw again.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SkipHeights(blocksPerDay)
	f2 := DrawFortune(cross(cur))
	uassert.Equal(t, fortuneText(fortuneIndex(bob.String(), currentDay())), f2)
	uassert.Equal(t, before+3, FortuneCount())

	// Two successful draws, two fortune points (the refused draw
	// rolled back, so it earned nothing).
	uassert.Equal(t, 2*pointsFortune, PointsOf(bob))
}

func TestBuyARound(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(charlie))
	SignGuestbook(cross(cur), "Charlie", "Kanpai!", "forest")

	// A proper round: 0.2 GNOT attached.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 200_000)))
	roundsBefore := RoundsBought()
	pouredBefore := TotalPoured()
	BuyARound(cross(cur), "To the Chochin Tavern!")
	uassert.Equal(t, roundsBefore+1, RoundsBought())
	uassert.Equal(t, pouredBefore+200_000, TotalPoured())

	// The toast is on the wall and on the home page, and charlie
	// tops the supporters board under his noren name.
	wall := Render("toasts")
	if !strings.Contains(wall, "To the Chochin Tavern!") {
		t.Fatalf("toast wall does not show the toast:\n%s", wall)
	}
	home := Render("")
	if !strings.Contains(home, "To the Chochin Tavern!") || !strings.Contains(home, "Charlie") {
		t.Fatalf("home page does not show the toast/supporter:\n%s", home)
	}

	// A sip is not a round: below the minimum price the call is
	// refused and the counters do not move.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1)))
	mustPanic(cur, t, "round below minimum price", func() {
		BuyARound(cross(cur), "just a sip")
	})
	uassert.Equal(t, roundsBefore+1, RoundsBought())
	uassert.Equal(t, pouredBefore+200_000, TotalPoured())

	// Noren (2) + one round (3) = 5 points: charlie is a Regular.
	uassert.Equal(t, pointsNoren+pointsRound, PointsOf(charlie))
	uassert.Equal(t, "Regular", RankOf(charlie))
}

func TestBottleKeep(cur realm, t *testing.T) {
	testing.SetHeight(2_000_000)
	testing.SetRealm(testing.NewUserRealm(erin))
	SignGuestbook(cross(cur), "Erin", "Save me a seat!", "gold")

	// No bottle yet: pouring is refused.
	mustPanic(cur, t, "pour with no bottle", func() {
		DrinkFromBottle(cross(cur))
	})
	if _, ok := BottlePoursLeft(erin); ok {
		t.Fatal("erin should have no bottle yet")
	}

	// Half price is not a bottle.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	mustPanic(cur, t, "bottle below price", func() {
		BuyBottle(cross(cur), "Erin's Reserve")
	})

	// A nameless bottle is refused (fresh buyer, full price).
	testing.SetRealm(testing.NewUserRealm(ken))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bottlePrice)))
	mustPanic(cur, t, "bottle with empty name", func() {
		BuyBottle(cross(cur), "   ")
	})

	// The real purchase: 1 GNOT, 10 pours, on the shelf.
	testing.SetRealm(testing.NewUserRealm(erin))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bottlePrice)))
	soldBefore := BottlesSold()
	BuyBottle(cross(cur), "Erin's Reserve")
	uassert.Equal(t, soldBefore+1, BottlesSold())
	left, ok := BottlePoursLeft(erin)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, bottlePours, left)
	shelf := Render("bottles")
	if !strings.Contains(shelf, "Erin's Reserve") || !strings.Contains(shelf, "Erin") {
		t.Fatalf("shelf does not show erin's bottle:\n%s", shelf)
	}
	// The shelf is a table now: Bottle | Keeper | Pours left.
	if !strings.Contains(shelf, "| Bottle | Keeper | Pours left |") {
		t.Fatalf("shelf is not rendered as a table:\n%s", shelf)
	}

	// While it has pours, no second bottle.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bottlePrice)))
	mustPanic(cur, t, "second bottle while pours remain", func() {
		BuyBottle(cross(cur), "One More")
	})

	// Pour it dry, one glass at a time.
	for want := bottlePours - 1; want >= 0; want-- {
		got := DrinkFromBottle(cross(cur))
		uassert.Equal(t, want, got)
	}
	// An empty bottle pours no more.
	mustPanic(cur, t, "pour from an empty bottle", func() {
		DrinkFromBottle(cross(cur))
	})

	// Dry at last: a fresh bottle may be bought.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bottlePrice)))
	BuyBottle(cross(cur), "Erin's Second")
	uassert.Equal(t, soldBefore+2, BottlesSold())
	left, _ = BottlePoursLeft(erin)
	uassert.Equal(t, bottlePours, left)
	shelf = Render("bottles")
	if !strings.Contains(shelf, "Erin's Second") {
		t.Fatalf("shelf does not show the replacement bottle:\n%s", shelf)
	}

	// Points: noren 2 + two bottles (5 each) + ten pours (1 each).
	uassert.Equal(t, pointsNoren+2*pointsBottle+bottlePours*pointsPour, PointsOf(erin))
}

func TestNomihodaiPass(cur realm, t *testing.T) {
	testing.SetHeight(3_000_000)
	testing.SetRealm(testing.NewUserRealm(frank))

	// No pass, no cheer.
	mustPanic(cur, t, "cheer without a pass", func() {
		SendCheer(cross(cur), "Cheers?")
	})
	uassert.Equal(t, false, PassActive(frank))

	// Half price buys no pass.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	mustPanic(cur, t, "pass below price", func() {
		BuyNomihodaiPass(cross(cur))
	})
	uassert.Equal(t, false, PassActive(frank))

	// The real pass: active now, expiring 720 blocks later.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", passPrice)))
	BuyNomihodaiPass(cross(cur))
	uassert.Equal(t, true, PassActive(frank))
	uassert.Equal(t, int64(3_000_000)+passDuration, PassUntilHeight(frank))

	// Cheers flow freely while the pass lives — twice, to prove
	// "unlimited" — and land on the toast wall.
	cheersBefore := CheersSent()
	SendCheer(cross(cur), "First cheer!")
	SendCheer(cross(cur), "Second cheer!")
	uassert.Equal(t, cheersBefore+2, CheersSent())
	wall := Render("toasts")
	if !strings.Contains(wall, "First cheer!") || !strings.Contains(wall, "Second cheer!") {
		t.Fatalf("toast wall does not show the cheers:\n%s", wall)
	}
	uassert.Equal(t, 2*pointsCheer, PointsOf(frank))

	// One block before expiry the pass still works…
	testing.SkipHeights(passDuration - 1)
	uassert.Equal(t, true, PassActive(frank))
	SendCheer(cross(cur), "Last one, surely")
	// …and at the expiry height it is done.
	testing.SkipHeights(1)
	uassert.Equal(t, false, PassActive(frank))
	mustPanic(cur, t, "cheer after the pass expired", func() {
		SendCheer(cross(cur), "One more?")
	})
	uassert.Equal(t, cheersBefore+3, CheersSent())
}

func TestIpponJime(cur realm, t *testing.T) {
	testing.SetHeight(4_000_000)

	// Nobody can join a session that does not exist.
	testing.SetRealm(testing.NewUserRealm(ivan))
	mustPanic(cur, t, "join with no open session", func() {
		JoinIpponJime(cross(cur))
	})

	// Grace opens; she is the first pair of hands.
	testing.SetRealm(testing.NewUserRealm(grace))
	heldBefore := IpponSessionsHeld()
	OpenIpponJime(cross(cur), "Launch night at the lantern")
	uassert.Equal(t, heldBefore, IpponSessionsHeld()) // still open, not yet recorded
	uassert.Equal(t, pointsClap, PointsOf(grace))

	// A second opening while one is live is refused.
	mustPanic(cur, t, "open while a session is open", func() {
		OpenIpponJime(cross(cur), "Another one")
	})

	// Henry joins: two hands in the room.
	testing.SetRealm(testing.NewUserRealm(henry))
	hands := JoinIpponJime(cross(cur))
	uassert.Equal(t, 2, hands)
	uassert.Equal(t, pointsClap, PointsOf(henry))

	// The same hands twice are refused — and so are the opener's.
	mustPanic(cur, t, "join twice", func() {
		JoinIpponJime(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(grace))
	mustPanic(cur, t, "opener joins again", func() {
		JoinIpponJime(cross(cur))
	})

	// The home page shows the open session.
	home := Render("")
	if !strings.Contains(home, "Launch night at the lantern") {
		t.Fatalf("home page does not show the open ippon-jime:\n%s", home)
	}

	// The window passes. Joining now is refused…
	testing.SkipHeights(ipponWindow)
	testing.SetRealm(testing.NewUserRealm(ivan))
	mustPanic(cur, t, "join after the window closed", func() {
		JoinIpponJime(cross(cur))
	})
	// …and the closed session already shows in the hall of fame.
	page := Render("ipponjime")
	if !strings.Contains(page, "Launch night at the lantern") || !strings.Contains(page, "2 hands") {
		t.Fatalf("hall of fame does not show the closed session:\n%s", page)
	}

	// The next successful opening records it in the history, and a
	// fresh session can run.
	testing.SetRealm(testing.NewUserRealm(grace))
	OpenIpponJime(cross(cur), "Second clap")
	uassert.Equal(t, heldBefore+1, IpponSessionsHeld())
	testing.SetRealm(testing.NewUserRealm(henry))
	hands = JoinIpponJime(cross(cur))
	uassert.Equal(t, 2, hands)
}

func TestRegularRanks(cur realm, t *testing.T) {
	testing.SetHeight(5_000_000)
	testing.SetRealm(testing.NewUserRealm(judy))

	uassert.Equal(t, 0, PointsOf(judy))
	uassert.Equal(t, "Newcomer", RankOf(judy))

	// Noren: +2 → still a Newcomer.
	SignGuestbook(cross(cur), "Judy", "Just looking… for now", "violet")
	uassert.Equal(t, 2, PointsOf(judy))
	uassert.Equal(t, "Newcomer", RankOf(judy))

	// A bottle: +5 → 7, a Regular.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bottlePrice)))
	BuyBottle(cross(cur), "Judy's Bottle")
	uassert.Equal(t, 7, PointsOf(judy))
	uassert.Equal(t, "Regular", RankOf(judy))

	// One pour (+1) and three rounds (+3 each): 17, a Tavern Friend.
	DrinkFromBottle(cross(cur))
	for i := 0; i < 3; i++ {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", minRoundPrice)))
		BuyARound(cross(cur), "Kanpai!")
	}
	uassert.Equal(t, 17, PointsOf(judy))
	uassert.Equal(t, "Tavern Friend", RankOf(judy))

	// The board on the home page knows her name and rank.
	home := Render("")
	if !strings.Contains(home, "Judy") || !strings.Contains(home, "Tavern Friend") {
		t.Fatalf("home page does not show judy as a top regular:\n%s", home)
	}
}
