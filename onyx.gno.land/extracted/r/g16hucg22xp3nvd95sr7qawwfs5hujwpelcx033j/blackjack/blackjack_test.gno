// Unit tests for Blackjack Dojo. Tests call the internal functions
// directly with explicit addresses, the same pattern as Tap Dojo.
// Tests share realm state, so every test uses its own addresses.
// Banker payouts are not covered here: a unit test cannot be a tx,
// so tests check the payout lists returned by the internal
// functions instead of the coin sends.
package blackjack

import (
	"chain"
	"strings"
	"testing"
)

func check(t *testing.T, cond bool, msg string) {
	if !cond {
		t.Error(msg)
	}
}

func checkEq(t *testing.T, got, want int64, msg string) {
	if got != want {
		t.Errorf("%s: got %d, want %d", msg, got, want)
	}
}

func mustPanic(t *testing.T, msg string, f func()) {
	defer func() {
		if recover() == nil {
			t.Error("expected panic: " + msg)
		}
	}()
	f()
}

func TestRegisterStarter(t *testing.T) {
	alice := address("g1bjregister000000000000000000000")
	register(alice, 2)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.level), 1, "new player is level 1")
	checkEq(t, ps.xp, 0, "new player has 0 XP")
	checkEq(t, int64(ps.chips), 1000, "new player starts with 1000 chips")
	checkEq(t, int64(ps.fighter), 2, "starter fighter is 2")
	check(t, ps.unlocked[1] && ps.unlocked[2] && ps.unlocked[3], "all 3 commons unlocked at register")
	check(t, !ps.unlocked[4], "rare locked at register")
}

func TestRegisterBadStarter(t *testing.T) {
	mustPanic(t, "starter 0", func() {
		register(address("g1bjbad00000000000000000000000000"), 0)
	})
	mustPanic(t, "starter 4", func() {
		register(address("g1bjbad4000000000000000000000000"), 4)
	})
}

func TestRegisterTwice(t *testing.T) {
	alice := address("g1bjtwice00000000000000000000000")
	register(alice, 1)
	mustPanic(t, "register twice", func() {
		register(alice, 1)
	})
}

func TestLevelMath(t *testing.T) {
	checkEq(t, int64(levelFor(0)), 1, "0 XP is level 1")
	checkEq(t, int64(levelFor(19)), 1, "19 XP is level 1")
	checkEq(t, int64(levelFor(20)), 2, "20 XP is level 2")
	checkEq(t, int64(levelFor(379)), 19, "379 XP is level 19")
	checkEq(t, int64(levelFor(380)), 20, "380 XP is level 20, reachable in 30 to 50 hands")
	checkEq(t, int64(levelFor(1980)), 100, "1980 XP is level 100")
}

func TestHandValue(t *testing.T) {
	checkEq(t, int64(handValue([]int{0, 12})), 21, "ace plus king is 21")
	checkEq(t, int64(handValue([]int{0, 0})), 12, "two aces are 12")
	checkEq(t, int64(handValue([]int{0, 9, 12})), 21, "ace 10 king is 21, ace counts 1")
	checkEq(t, int64(handValue([]int{9, 10, 11})), 30, "10 jack queen busts at 30")
	checkEq(t, int64(handValue([]int{4, 5})), 11, "5 plus 6 is 11")
	check(t, isBlackjack([]int{0, 12}), "ace king is blackjack")
	check(t, !isBlackjack([]int{0, 12, 1}), "three cards cannot be blackjack")
}

func TestDeckShuffle(t *testing.T) {
	d := shuffleDeck(12345)
	checkEq(t, int64(len(d)), 52, "deck has 52 cards")
	seen := map[int]bool{}
	for _, c := range d {
		check(t, c >= 0 && c < 52, "card in range")
		check(t, !seen[c], "no duplicate card")
		seen[c] = true
	}
	d2 := shuffleDeck(12345)
	same := true
	for i := range d {
		if d[i] != d2[i] {
			same = false
		}
	}
	check(t, same, "same seed shuffles the same way")
	d3 := shuffleDeck(999)
	diff := false
	for i := range d {
		if d[i] != d3[i] {
			diff = true
		}
	}
	check(t, diff, "different seed shuffles differently")
}

func TestStartGameBadBet(t *testing.T) {
	alice := address("g1bjbadbet000000000000000000000")
	register(alice, 1)
	mustPanic(t, "bet 5", func() { startGame(alice, 5, 100) })
	mustPanic(t, "bet 200", func() { startGame(alice, 200, 100) })
	mustPanic(t, "bet 0", func() { startGame(alice, 0, 100) })
}

func TestStartGameDeductsBet(t *testing.T) {
	alice := address("g1bjdeduct000000000000000000000")
	register(alice, 1)
	startGame(alice, 100, 100)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.chips), 900, "100 chip bet deducted")
	h := findHand(alice)
	check(t, h != nil && h.status == "active", "hand is active after deal")
	checkEq(t, int64(len(h.pCards)), 2, "player dealt 2 cards")
	checkEq(t, int64(len(h.dCards)), 2, "dealer dealt 2 cards")
	mustPanic(t, "second hand while active", func() { startGame(alice, 10, 101) })
}

func TestChipsRefillWhenBroke(t *testing.T) {
	alice := address("g1bjrefill000000000000000000000")
	register(alice, 1)
	ps := mustPlayer(alice)
	ps.chips = 0
	startGame(alice, 10, 100)
	checkEq(t, int64(ps.chips), 990, "broke player refills to 1000 then bets 10")
}

// playToEnd hits or stands until the hand finishes, for tests that
// only need a settled hand, not a specific outcome.
func playToEnd(t *testing.T, user address) {
	for i := 0; i < 20; i++ {
		h := findHand(user)
		if h == nil || h.status != "active" {
			return
		}
		if handValue(h.pCards) < 17 {
			hit(user)
		} else {
			stand(user)
		}
	}
	t.Error("hand did not finish")
}

func TestHandSettlesAndPaysXP(t *testing.T) {
	alice := address("g1bjsettle00000000000000000000")
	register(alice, 1)
	startGame(alice, 10, 100)
	playToEnd(t, alice)
	h := findHand(alice)
	check(t, h.status == "finished", "hand finished")
	ps := mustPlayer(alice)
	check(t, h.result == "win" || h.result == "lose" || h.result == "push" || h.result == "blackjack" || h.result == "dealerblackjack", "result is one of the known outcomes")
	switch h.result {
	case "win":
		checkEq(t, int64(ps.chips), 1010, "win pays 1:1, 1000 minus 10 plus 20")
		checkEq(t, ps.xp, 20, "win pays 20 XP")
	case "blackjack":
		checkEq(t, int64(ps.chips), 1015, "blackjack pays 3:2 on a 10 bet")
		checkEq(t, ps.xp, 30, "blackjack pays 30 XP")
	case "push":
		checkEq(t, int64(ps.chips), 1000, "push returns the bet")
		checkEq(t, ps.xp, 5, "push pays 5 XP")
	default:
		checkEq(t, int64(ps.chips), 990, "lose keeps the bet")
		checkEq(t, ps.xp, 0, "lose pays 0 XP")
	}
}

func TestHitBust(t *testing.T) {
	alice := address("g1bjbust0000000000000000000000")
	register(alice, 1)
	// Keep dealing hands until one busts on a hit, bounded so the
	// test always ends. A forced bust is covered by TestForcedBust.
	for h := 100; h < 200; h++ {
		startGame(alice, 10, int64(h))
		hand := findHand(alice)
		if hand.status != "active" {
			continue
		}
		hit(alice)
		if hand.status == "finished" && hand.result == "lose" && handValue(hand.pCards) > 21 {
			return
		}
		if hand.status == "active" {
			stand(alice)
		}
	}
	t.Error("no bust found in 100 seeded hands")
}

func TestForcedBust(t *testing.T) {
	alice := address("g1bjforcedbust000000000000000")
	register(alice, 1)
	startGame(alice, 10, 100)
	h := findHand(alice)
	h.pCards = []int{9, 10} // 20
	h.deck = []int{11}      // queen, 10, busts
	h.deckIdx = 0
	hit(alice)
	check(t, h.status == "finished", "bust finishes the hand")
	checkEq(t, int64(handValue(h.pCards)), 30, "20 plus queen is 30")
	check(t, h.result == "lose", "bust loses")
}

func TestDoubleDown(t *testing.T) {
	alice := address("g1bjdouble0000000000000000000")
	register(alice, 1)
	startGame(alice, 25, 100)
	h := findHand(alice)
	if h.status != "active" {
		t.Skip("natural blackjack at the deal, double not applicable")
	}
	// Force a bust on the double card, so the settlement does not
	// move the chips after the double payment.
	h.pCards = []int{9, 10} // 20
	h.deck = []int{11}      // queen, 10, busts
	h.deckIdx = 0
	before := mustPlayer(alice).chips
	doubleDown(alice)
	check(t, h.status == "finished", "double draws one card then stands")
	checkEq(t, int64(h.bet), 50, "bet doubled to 50")
	checkEq(t, int64(before-mustPlayer(alice).chips), 25, "double cost 25 more chips")
	mustPanic(t, "double after finish", func() { doubleDown(alice) })
}

func TestDoubleDownNeedsChips(t *testing.T) {
	alice := address("g1bjdoublenochips00000000000")
	register(alice, 1)
	ps := mustPlayer(alice)
	startGame(alice, 100, 100)
	h := findHand(alice)
	if h.status != "active" {
		t.Skip("natural blackjack at the deal")
	}
	ps.chips = 50
	mustPanic(t, "double with 50 chips on a 100 bet", func() { doubleDown(alice) })
}

func TestDealerStandsOn17(t *testing.T) {
	alice := address("g1bjdealer170000000000000000")
	register(alice, 1)
	startGame(alice, 10, 100)
	h := findHand(alice)
	h.pCards = []int{4, 5}  // 11
	h.dCards = []int{9, 6}  // 17, dealer must stand
	h.deck = []int{12}
	h.deckIdx = 0
	stand(alice)
	checkEq(t, int64(len(h.dCards)), 2, "dealer stands on 17 and draws nothing")
}

func TestMilestoneClaim(t *testing.T) {
	alice := address("g1bjmilestone0000000000000000")
	register(alice, 1)
	milestonePot = 100_000_000
	addXP(mustPlayer(alice), 380) // level 20
	checkEq(t, int64(mustPlayer(alice).level), 20, "380 XP is level 20")
	amt := claimMilestone(alice, 20)
	checkEq(t, amt, 10_000_000, "level 20 pays 10 GNOT")
	checkEq(t, milestonePot, 90_000_000, "pot drops by the reward")
	mustPanic(t, "claim twice", func() { claimMilestone(alice, 20) })
	mustPanic(t, "level 50 too low", func() { claimMilestone(alice, 50) })
}

func TestMilestoneEmptyPot(t *testing.T) {
	alice := address("g1bjmileempty000000000000000")
	register(alice, 1)
	milestonePot = 5_000_000
	addXP(mustPlayer(alice), 380)
	mustPanic(t, "claim with pot below reward", func() { claimMilestone(alice, 20) })
	check(t, !mustPlayer(alice).claimed[20], "failed claim does not mark claimed")
}

func TestMilestone100UnlocksFighter11(t *testing.T) {
	alice := address("g1bjmile1000000000000000000")
	register(alice, 1)
	milestonePot = 200_000_000
	addXP(mustPlayer(alice), 1980) // level 100
	checkEq(t, int64(mustPlayer(alice).level), 100, "1980 XP is level 100")
	amt := claimMilestone(alice, 100)
	checkEq(t, amt, 50_000_000, "level 100 pays 50 GNOT")
	check(t, mustPlayer(alice).unlocked[11], "level 100 claim unlocks fighter 11")
	switchFighter(alice, 11)
	checkEq(t, int64(mustPlayer(alice).fighter), 11, "fighter 11 can be switched to")
}

func TestSeedPot(t *testing.T) {
	before := milestonePot
	seedPot(chain.Coins{{"ugnot", 7_000_000}})
	checkEq(t, milestonePot, before+7_000_000, "seed adds to the pot")
	mustPanic(t, "seed zero", func() { seedPot(chain.Coins{{"ugnot", 0}}) })
	mustPanic(t, "seed wrong denom", func() { seedPot(chain.Coins{{"gnot", 100}}) })
}

func TestUnlockThresholds(t *testing.T) {
	alice := address("g1bjunlock000000000000000000")
	register(alice, 1)
	mustPanic(t, "rare at level 1", func() { unlockFighter(alice, 4) })
	mustPanic(t, "switch to locked rare", func() { switchFighter(alice, 4) })
	addXP(mustPlayer(alice), 80) // level 5
	unlockFighter(alice, 4)
	switchFighter(alice, 4)
	checkEq(t, int64(mustPlayer(alice).fighter), 4, "switched to rare at level 5")
	mustPanic(t, "epic at level 5", func() { unlockFighter(alice, 7) })
	mustPanic(t, "legendary at level 5", func() { unlockFighter(alice, 10) })
	mustPanic(t, "fighter 11 at level 5", func() { unlockFighter(alice, 11) })
	addXP(mustPlayer(alice), 300) // 380 total, level 20
	unlockFighter(alice, 10)
	check(t, mustPlayer(alice).unlocked[10], "legendary unlocks at level 20")
	mustPanic(t, "unknown fighter 12", func() { unlockFighter(alice, 12) })
}

func TestPvPQueueAndMatch(t *testing.T) {
	a := address("g1bjpvpa00000000000000000000000")
	b := address("g1bjpvpb00000000000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 1_000_000}}
	id := joinQueue(a, 1, stake, 1000)
	checkEq(t, int64(id), -1, "first player waits in queue")
	mustPanic(t, "queue twice", func() { joinQueue(a, 1, stake, 1001) })
	id = joinQueue(b, 1, stake, 1002)
	check(t, id >= 0, "second player matches at once")
	m := mustMatch(id)
	checkEq(t, m.pot, 2_000_000, "pot is both stakes, 2 GNOT")
	check(t, m.status == "active", "match is active")
	checkEq(t, int64(len(m.p1Cards)), 2, "p1 dealt 2 cards")
	checkEq(t, int64(len(m.p2Cards)), 2, "p2 dealt 2 cards")
	checkEq(t, int64(len(m.dCards)), 2, "dealer dealt 2 cards")
	check(t, m.turn == a, "first in queue acts first")
	checkEq(t, m.deadline, 1002+600, "timeout is 600 blocks after the match starts")
}

func TestPvPWrongTierNoMatch(t *testing.T) {
	a := address("g1bjpvptier10000000000000000")
	b := address("g1bjpvptier20000000000000000")
	register(a, 1)
	register(b, 2)
	stake1 := chain.Coins{{"ugnot", 1_000_000}}
	stake5 := chain.Coins{{"ugnot", 5_000_000}}
	checkEq(t, int64(joinQueue(a, 1, stake1, 1000)), -1, "tier 1 waits")
	checkEq(t, int64(joinQueue(b, 5, stake5, 1001)), -1, "tier 5 does not match tier 1")
	amt, _ := leaveQueue(a)
	checkEq(t, amt, 1_000_000, "leaving the queue refunds the 1 GNOT stake")
	amt, _ = leaveQueue(b)
	checkEq(t, amt, 5_000_000, "leaving the queue refunds the 5 GNOT stake")
	mustPanic(t, "leave when not queued", func() { leaveQueue(a) })
}

func TestPvPWrongStakePanics(t *testing.T) {
	a := address("g1bjpvpstake0000000000000000")
	register(a, 1)
	mustPanic(t, "2 GNOT is not a tier", func() {
		joinQueue(a, 2, chain.Coins{{"ugnot", 2_000_000}}, 1000)
	})
	mustPanic(t, "underpaying tier 1", func() {
		joinQueue(a, 1, chain.Coins{{"ugnot", 500_000}}, 1000)
	})
}

// playPvP finishes a match by standing both players, then returns
// the payout list from the settling action.
func playPvP(t *testing.T, a, b address, id int) []payout {
	p := pvpStand(a, id)
	if p != nil {
		return p
	}
	return pvpStand(b, id)
}

func TestPvPSettlesWithFeeSplit(t *testing.T) {
	a := address("g1bjpvpfee100000000000000000")
	b := address("g1bjpvpfee200000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 10_000_000}}
	joinQueue(a, 10, stake, 1000)
	id := joinQueue(b, 10, stake, 1001)
	m := mustMatch(id)
	// Force a clear winner: p1 has 20, p2 has 18, dealer has 17.
	m.p1Cards = []int{9, 10} // 20
	m.p2Cards = []int{8, 9}  // 18
	m.dCards = []int{9, 6}   // 17
	p := playPvP(t, a, b, id)
	check(t, m.status == "finished", "match finished after both stand")
	check(t, m.winner == a, "20 beats 18, p1 wins")
	checkEq(t, int64(len(p)), 2, "winner payout plus builder fee")
	checkEq(t, p[0].amt, 18_000_000, "winner takes 90% of the 20 GNOT pot")
	checkEq(t, p[1].amt, 2_000_000, "builder takes 10% of the pot")
	check(t, p[0].to == a, "winner payout goes to the winner")
	check(t, p[1].to == builderAddr, "fee payout goes to the builder")
	checkEq(t, int64(mustPlayer(a).pvpWins), 1, "winner has 1 PvP win")
	checkEq(t, mustPlayer(a).xp, 40, "PvP win pays 40 XP")
	checkEq(t, mustPlayer(b).xp, 10, "PvP loss pays 10 XP")
}

func TestPvPTieRefundsNoFee(t *testing.T) {
	a := address("g1bjpvptie100000000000000000")
	b := address("g1bjpvptie200000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 5_000_000}}
	joinQueue(a, 5, stake, 1000)
	id := joinQueue(b, 5, stake, 1001)
	m := mustMatch(id)
	m.p1Cards = []int{9, 10} // 20
	m.p2Cards = []int{9, 10} // 20
	m.dCards = []int{9, 6}   // 17
	p := playPvP(t, a, b, id)
	check(t, m.status == "finished", "tie match finished")
	check(t, m.winner == address(""), "tie has no winner")
	checkEq(t, int64(len(p)), 2, "tie refunds both players")
	checkEq(t, p[0].amt, 5_000_000, "p1 refunded in full")
	checkEq(t, p[1].amt, 5_000_000, "p2 refunded in full")
	checkEq(t, mustPlayer(a).xp, 10, "tie pays 10 XP each")
	checkEq(t, mustPlayer(b).xp, 10, "tie pays 10 XP each")
}

func TestPvPTimeoutForfeit(t *testing.T) {
	a := address("g1bjpvptime10000000000000000")
	b := address("g1bjpvptime20000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 1_000_000}}
	joinQueue(a, 1, stake, 1000)
	id := joinQueue(b, 1, stake, 1001)
	m := mustMatch(id)
	mustPanic(t, "timeout before deadline", func() { claimTimeout(id, 1500) })
	p := claimTimeout(id, 1700)
	check(t, m.status == "finished", "timeout finishes the match")
	check(t, m.winner == b, "p1 never acted, p2 wins the pot")
	checkEq(t, int64(len(p)), 2, "timeout pays winner plus builder fee")
	checkEq(t, p[0].amt, 1_800_000, "timeout winner takes 90% of the 2 GNOT pot")
	checkEq(t, p[1].amt, 200_000, "timeout builder fee is 10%")
	mustPanic(t, "timeout twice", func() { claimTimeout(id, 1800) })
}

func TestPvPTurnEnforced(t *testing.T) {
	a := address("g1bjpvpturn10000000000000000")
	b := address("g1bjpvpturn20000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 1_000_000}}
	joinQueue(a, 1, stake, 1000)
	id := joinQueue(b, 1, stake, 1001)
	mustPanic(t, "p2 acts first", func() { pvpHit(b, id) })
	mustPanic(t, "p2 stands first", func() { pvpStand(b, id) })
}

func TestLeaderboard(t *testing.T) {
	a := address("g1bjleada000000000000000000000")
	b := address("g1bjleadb000000000000000000000")
	register(a, 1)
	register(b, 2)
	addXP(mustPlayer(a), 100)
	addXP(mustPlayer(b), 300)
	rows := Leaderboard()
	posA, posB := -1, -1
	for i, p := range rows {
		if p.user == a {
			posA = i
		}
		if p.user == b {
			posB = i
		}
	}
	check(t, posA >= 0 && posB >= 0, "both players appear on the leaderboard")
	check(t, posB < posA, "higher XP player ranks above lower XP player")
}

func TestRender(t *testing.T) {
	alice := address("g1bjrender000000000000000000")
	register(alice, 3)
	addXP(mustPlayer(alice), 50)
	out := Render("g1bjrender000000000000000000")
	check(t, strings.Contains(out, "LEVEL 3"), "render shows level 3 for 50 XP")
	check(t, strings.Contains(out, "XP 50"), "render shows 50 XP")
	check(t, strings.Contains(out, "CHIPS 1000"), "render shows 1000 chips")
	check(t, strings.Contains(out, "FIGHTER 3"), "render shows fighter 3")
	fighters := Render("fighters/g1bjrender000000000000000000")
	check(t, strings.Contains(fighters, "FIGHTER 1 Daichi Mori Common 1"), "fighters render lists Daichi unlocked")
	check(t, strings.Contains(fighters, "FIGHTER 11 Renji Aozora Epic 0"), "fighters render lists fighter 11 locked")
	check(t, strings.Contains(fighters, "FIGHTER 10 Sora Amakaze Legendary 0"), "fighters render lists Sora locked")
	miles := Render("milestones/g1bjrender000000000000000000")
	check(t, strings.Contains(miles, "MILESTONE 20 10000000 0 0"), "milestones render lists level 20 unpaid")
	lb := Render("leaderboard")
	check(t, strings.Contains(lb, "LEADER"), "leaderboard render has rows")
	startGame(alice, 10, 100)
	hand := Render("hand/g1bjrender000000000000000000")
	check(t, strings.Contains(hand, "HAND"), "hand render shows the active hand")
}
