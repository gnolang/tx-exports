package tavern

import (
	"strings"
	"testing"
)

// Test addresses: distinct bech32 strings. NewUserRealm wraps the address
// without checksum validation, so readable literals are fine in tests.
var (
	alice   = address("g1alice")
	bob     = address("g1bob")
	charlie = address("g1charlie")
)

// resetState clears realm state between tests (state is shared across
// test functions in one `gno test` run).
func resetState() {
	seats = [maxSeats]seat{}
	seatOf = map[address]int{}
	cheers = map[address]int{}
	lastRoll = map[address]int{}
	lastQuest = map[address]int{}
	roundsBought = map[address]int{}
	lastEarn = map[address]int64{}
	rollCount = 0
	questCount = 0
	totalRolls = 0
	totalRounds = 0
}

func check(t *testing.T, cond bool, msg string) {
	t.Helper()
	if !cond {
		t.Fatalf("check failed: %s", msg)
	}
}

func checkEqStr(t *testing.T, want, got string) {
	t.Helper()
	if want != got {
		t.Fatalf("want %q, got %q", want, got)
	}
}

func checkEqInt(t *testing.T, want, got int) {
	t.Helper()
	if want != got {
		t.Fatalf("want %d, got %d", want, got)
	}
}

func TestTakeSeat(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	msg := TakeSeat(cross(cur), "Alice")
	checkEqStr(t, "Seat 1 is yours, Alice! Welcome to the tavern.", msg)
	checkEqInt(t, 1, SeatsTaken())

	// Same caller cannot take a second seat.
	msg = TakeSeat(cross(cur), "Alice again")
	checkEqStr(t, "You already have a seat. Roll the dice or draw a quest!", msg)
	checkEqInt(t, 1, SeatsTaken())

	// Another patron gets the next stool.
	testing.SetRealm(testing.NewUserRealm(bob))
	msg = TakeSeat(cross(cur), "Bob")
	checkEqStr(t, "Seat 2 is yours, Bob! Welcome to the tavern.", msg)
	checkEqInt(t, 2, SeatsTaken())
}

func TestTakeSeatFull(cur realm, t *testing.T) {
	resetState()
	// Fill all 12 stools with distinct patrons.
	for i := 0; i < maxSeats; i++ {
		patron := address("g1patron" + string(rune('a'+i)))
		testing.SetRealm(testing.NewUserRealm(patron))
		msg := TakeSeat(cross(cur), "Patron")
		check(t, strings.HasPrefix(msg, "Seat "), "expected seat message, got "+msg)
	}
	checkEqInt(t, maxSeats, SeatsTaken())

	// A 13th patron is turned away.
	testing.SetRealm(testing.NewUserRealm(charlie))
	msg := TakeSeat(cross(cur), "Charlie")
	checkEqStr(t, "The tavern is full — all 12 stools are taken. Come back later!", msg)
	checkEqInt(t, maxSeats, SeatsTaken())
}

func TestLeaveSeat(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	// Leaving without a seat is a no-op message.
	msg := LeaveSeat(cross(cur))
	checkEqStr(t, "You have no seat to leave.", msg)

	TakeSeat(cross(cur), "Alice")
	checkEqInt(t, 1, SeatsTaken())
	msg = LeaveSeat(cross(cur))
	checkEqStr(t, "You leave seat 1. The stool stays warm for your return.", msg)
	checkEqInt(t, 0, SeatsTaken())

	// The freed stool can be taken again.
	msg = TakeSeat(cross(cur), "Alice")
	checkEqStr(t, "Seat 1 is yours, Alice! Welcome to the tavern.", msg)
}

func TestRollDice(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	TakeSeat(cross(cur), "Alice")

	// 30 rolls: every roll in 1..6, cheers accounting exact (roll, +4 on a 6).
	total := 0
	for i := 0; i < 30; i++ {
		delete(lastEarn, alice) // test height is fixed; skip the cooldown
		before := CheersOf(alice)
		msg := RollDice(cross(cur))
		roll := LastRollOf(alice)
		check(t, roll >= 1 && roll <= 6, "roll out of range")
		earned := roll
		if roll == 6 {
			earned += 4
			check(t, strings.Contains(msg, "Critical roll!"), "missing critical message: "+msg)
		}
		checkEqInt(t, before+earned, CheersOf(alice))
		total += earned
	}
	checkEqInt(t, total, CheersOf(alice))
	checkEqInt(t, 30, totalRolls)
	checkEqInt(t, total, TotalCheers())
}

func TestPickQuest(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	TakeSeat(cross(cur), "Bob")

	// 12 draws: every draw grants one of the six quest rewards.
	for i := 0; i < 12; i++ {
		delete(lastEarn, bob) // test height is fixed; skip the cooldown
		before := CheersOf(bob)
		PickQuest(cross(cur))
		idx := LastQuestOf(bob)
		check(t, idx >= 0 && idx < len(quests), "quest index out of range")
		checkEqInt(t, before+quests[idx].reward, CheersOf(bob))
	}
	checkEqInt(t, 12, questCount)
}

func TestBuyRound(cur realm, t *testing.T) {
	resetState()

	// Unseated patron cannot buy, even with enough cheers.
	testing.SetRealm(testing.NewUserRealm(alice))
	cheers[alice] = 20
	msg := BuyRound(cross(cur))
	checkEqStr(t, "Take a seat first — rounds are bought from a stool.", msg)
	checkEqInt(t, 20, CheersOf(alice))
	checkEqInt(t, 0, RoundsBought(alice))
	checkEqInt(t, 0, TotalRounds())

	// Seated, exactly 10 cheers: buy drains exactly 10, counts 1 round.
	TakeSeat(cross(cur), "Alice")
	cheers[alice] = 10
	msg = BuyRound(cross(cur))
	check(t, strings.Contains(msg, "-10 cheers"), "missing -10 in message: "+msg)
	check(t, strings.Contains(msg, "Rounds bought: 1"), "missing rounds count: "+msg)
	checkEqInt(t, 0, CheersOf(alice))
	checkEqInt(t, 1, RoundsBought(alice))
	checkEqInt(t, 1, TotalRounds())
	checkEqInt(t, 0, TotalCheers())

	// Broke patron cannot buy again; state untouched.
	msg = BuyRound(cross(cur))
	check(t, strings.Contains(msg, "costs 10 cheers"), "missing cost message: "+msg)
	checkEqInt(t, 0, CheersOf(alice))
	checkEqInt(t, 1, RoundsBought(alice))
	checkEqInt(t, 1, TotalRounds())

	// Second patron: 25 cheers buys once, keeps 15, total rounds 2.
	testing.SetRealm(testing.NewUserRealm(bob))
	TakeSeat(cross(cur), "Bob")
	cheers[bob] = 25
	msg = BuyRound(cross(cur))
	checkEqInt(t, 15, CheersOf(bob))
	checkEqInt(t, 1, RoundsBought(bob))
	checkEqInt(t, 2, TotalRounds())
	checkEqInt(t, 15, TotalCheers())

	// Render shows the sink: hall stats and patron page.
	hall := Render("")
	check(t, strings.Contains(hall, "**2** rounds bought"), "hall missing rounds: "+hall)
	patron := Render("patron/" + bob.String())
	check(t, strings.Contains(patron, "1 round bought"), "patron missing round count: "+patron)
}

func TestLeaderboard(t *testing.T) {
	resetState()
	// Direct state setup: alice 10, bob 25, charlie 15 cheers.
	cheers[alice] = 10
	cheers[bob] = 25
	cheers[charlie] = 15

	board := topPatrons(5)
	checkEqInt(t, 3, len(board))
	check(t, board[0].who == bob, "board[0] should be bob")
	checkEqInt(t, 25, board[0].cheers)
	check(t, board[1].who == charlie, "board[1] should be charlie")
	checkEqInt(t, 15, board[1].cheers)
	check(t, board[2].who == alice, "board[2] should be alice")
	checkEqInt(t, 10, board[2].cheers)

	// Top-2 limit respected.
	checkEqInt(t, 2, len(topPatrons(2)))
	checkEqInt(t, 50, TotalCheers())
}

func TestCleanName(t *testing.T) {
	checkEqStr(t, "Alice", cleanName("Alice"))
	checkEqStr(t, "Alice", cleanName("**Alice**"))
	checkEqStr(t, "Alice Bob x", cleanName("Alice [Bob] (x)"))
	checkEqStr(t, "", cleanName("***###"))
	checkEqInt(t, 24, len(cleanName("abcdefghijklmnopqrstuvwxyz0123456789")))
}

func TestRender(t *testing.T) {
	resetState()
	cheers[alice] = 10
	cheers[bob] = 25
	seats[0] = seat{taken: true, who: alice, name: "Alice"}
	seatOf[alice] = 0

	hall := Render("")
	check(t, strings.Contains(hall, "Tavern Tales"), "hall missing title")
	check(t, strings.Contains(hall, "1 / 12"), "hall missing seat count")
	check(t, strings.Contains(hall, "**35** cheers raised"), "hall missing total cheers")
	check(t, strings.Contains(hall, alice.String()), "hall missing alice")
	check(t, strings.Contains(hall, "Slay the Cellar Rat"), "hall missing quest")

	seatsPage := Render("seats")
	check(t, strings.Contains(seatsPage, "Alice"), "seats missing Alice")
	check(t, strings.Contains(seatsPage, "(empty)"), "seats missing empty marker")

	board := Render("board")
	check(t, strings.Contains(board, bob.String()), "board missing bob")
	check(t, strings.Contains(board, "25 cheers"), "board missing 25 cheers")

	questsPage := Render("quests")
	check(t, strings.Contains(questsPage, "Brew a Mystery Ale"), "quests missing ale quest")

	patron := Render("patron/" + alice.String())
	check(t, strings.Contains(patron, "seat 1"), "patron missing seat")
	check(t, strings.Contains(patron, "10 cheers"), "patron missing cheers")

	unknown := Render("cellar")
	check(t, strings.Contains(unknown, "Unknown corner"), "unknown path missing hint")
}

// TestRenderPolish: gnoweb-correct links (absolute colon-subpath form and
// $help tx forms), patron detail lines, and router tolerance. A bare
// "/seats" href 404s on gnoweb, so no rendered page may contain one.
func TestRenderPolish(t *testing.T) {
	resetState()
	cheers[alice] = 10
	cheers[bob] = 25
	seats[0] = seat{taken: true, who: alice, name: "Alice"}
	seatOf[alice] = 0
	lastRoll[alice] = 6
	lastQuest[alice] = 2 // Brew a Mystery Ale

	pages := []string{Render(""), Render("seats"), Render("board"), Render("quests"), Render("patron/" + alice.String())}
	for _, page := range pages {
		for _, broken := range []string{"](/seats)", "](/board)", "](/quests)"} {
			check(t, !strings.Contains(page, broken), "broken root-relative link "+broken+" found: "+page)
		}
		check(t, strings.Contains(page, webPath+":seats"), "page missing seats link: "+page)
		check(t, strings.Contains(page, webPath+"$help&func=RollDice"), "page missing RollDice tx link: "+page)
	}

	hall := pages[0]
	check(t, strings.Contains(hall, "How to play"), "hall missing how-to-play")
	check(t, strings.Contains(hall, "[Alice]("+webPath+":patron/"+alice.String()+")"), "hall missing linked patron name: "+hall)

	board := pages[2]
	check(t, strings.Contains(board, "🥇 "), "board missing top medal: "+board)

	patron := pages[4]
	check(t, strings.Contains(patron, "Last dice roll: **6**"), "patron missing last roll: "+patron)
	check(t, strings.Contains(patron, "Brew a Mystery Ale"), "patron missing last quest: "+patron)
	check(t, strings.Contains(patron, "ready to earn"), "patron missing earn status: "+patron)

	// Router tolerates surrounding slashes and a query string.
	checkEqStr(t, Render("seats"), Render("/seats/"))
	checkEqStr(t, Render("board"), Render("board?x=1"))

	// Unseated patron: earn status points at the seat gate.
	stranger := Render("patron/" + charlie.String())
	check(t, strings.Contains(stranger, "take a seat first"), "stranger earn status: "+stranger)
	check(t, strings.Contains(stranger, "none yet"), "stranger missing empty history: "+stranger)
}

// TestEarnGate: earning requires a seat, and the cooldown blocks a
// second earning action (dice or quest) at the same chain height.
func TestEarnGate(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	// Unseated: neither dice nor quest earns, counters untouched.
	msg := RollDice(cross(cur))
	check(t, strings.Contains(msg, "Take a seat first"), "unseated roll: "+msg)
	msg = PickQuest(cross(cur))
	check(t, strings.Contains(msg, "Take a seat first"), "unseated quest: "+msg)
	checkEqInt(t, 0, CheersOf(alice))
	checkEqInt(t, 0, totalRolls)
	checkEqInt(t, 0, questCount)

	// Seated: first roll earns; immediate quest is cooldown-blocked.
	TakeSeat(cross(cur), "Alice")
	RollDice(cross(cur))
	afterRoll := CheersOf(alice)
	check(t, afterRoll > 0, "seated roll should earn")
	msg = PickQuest(cross(cur))
	check(t, strings.Contains(msg, "catch your breath"), "cooldown quest: "+msg)
	checkEqInt(t, afterRoll, CheersOf(alice))
	checkEqInt(t, 0, questCount)

	// Cooldown is per-patron: bob, seated, earns at the same height.
	testing.SetRealm(testing.NewUserRealm(bob))
	TakeSeat(cross(cur), "Bob")
	PickQuest(cross(cur))
	check(t, CheersOf(bob) > 0, "bob should earn during alice cooldown")
}
