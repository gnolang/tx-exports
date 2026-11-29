// Unit tests for Battle Blackjack. Tests call the internal functions
// directly with explicit addresses, the same pattern as the old
// blackjack realm. Tests share realm state, so every test uses its
// own addresses. Banker payouts are not covered here: a unit test
// cannot be a tx, so tests check the payout lists returned by the
// internal functions instead of the coin sends.
package battle

import (
	"chain"
	"strconv"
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
	alice := address("g1bbregister000000000000000000000")
	register(alice, 2)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.level), 1, "new player is level 1")
	checkEq(t, ps.xp, 0, "new player has 0 XP")
	checkEq(t, int64(ps.fighter), 2, "starter fighter is 2")
	check(t, ps.unlocked[1] && ps.unlocked[2] && ps.unlocked[3], "all 3 commons unlocked at register")
	check(t, !ps.unlocked[4], "rare locked at register")
	check(t, ps.skills == [3]int{1, 2, 3}, "default loadout is skills 1, 2, 3")
}

func TestRegisterBadStarter(t *testing.T) {
	mustPanic(t, "starter 0", func() {
		register(address("g1bbbad00000000000000000000000000"), 0)
	})
	mustPanic(t, "starter 4", func() {
		register(address("g1bbbad4000000000000000000000000"), 4)
	})
}

func TestRegisterTwice(t *testing.T) {
	alice := address("g1bbtwice00000000000000000000000")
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

func TestZoneMath(t *testing.T) {
	checkEq(t, int64(stageIndex(1, 1)), 0, "zone 1 stage 1 is index 0")
	checkEq(t, int64(stageIndex(1, 9)), 8, "zone 1 stage 9 is index 8")
	checkEq(t, int64(stageIndex(2, 1)), 9, "zone 2 stage 1 is index 9")
	checkEq(t, int64(stageIndex(6, 9)), 53, "zone 6 stage 9 is index 53")
	checkEq(t, int64(aiMaxHP(0)), 70, "stage 1-1 AI has 70 HP")
	checkEq(t, int64(aiMaxHP(53)), 335, "stage 6-9 AI has 335 HP")
	checkEq(t, int64(aiStandAt(0)), 17, "early AI stands on 17")
	checkEq(t, int64(aiStandAt(18)), 16, "stage 19 AI stands on 16")
	checkEq(t, int64(aiStandAt(53)), 15, "last stage AI stands on 15")
	check(t, !aiUsesSkills(0), "early AI uses no skills")
	check(t, aiUsesSkills(18), "stage 19 AI uses skills")
	checkEq(t, int64(zoneOf(53)), 6, "index 53 is zone 6")
	checkEq(t, int64(stageOf(53)), 9, "index 53 is stage 9")
	mustPanic(t, "zone 0", func() { stageIndex(0, 1) })
	mustPanic(t, "zone 7", func() { stageIndex(7, 1) })
	mustPanic(t, "stage 0", func() { stageIndex(1, 0) })
	mustPanic(t, "stage 10", func() { stageIndex(1, 10) })
}

func TestSetSkills(t *testing.T) {
	alice := address("g1bbskills000000000000000000000")
	register(alice, 1)
	setSkills(alice, 4, 5, 6)
	ps := mustPlayer(alice)
	check(t, ps.skills == [3]int{4, 5, 6}, "loadout is 4, 5, 6")
	mustPanic(t, "duplicate skills", func() { setSkills(alice, 1, 1, 2) })
	mustPanic(t, "skill 0", func() { setSkills(alice, 0, 2, 3) })
	mustPanic(t, "skill 7", func() { setSkills(alice, 1, 2, 7) })
	check(t, ps.skills == [3]int{4, 5, 6}, "failed set does not change the loadout")
}

func TestStartCampaignLocked(t *testing.T) {
	alice := address("g1bblock000000000000000000000000")
	register(alice, 1)
	mustPanic(t, "stage 1-2 locked at start", func() { startCampaignBattle(alice, 1, 2, 100) })
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	check(t, b.status == "active", "battle is active")
	checkEq(t, int64(b.round), 1, "match starts at round 1")
	checkEq(t, int64(b.p1HP), 100, "player starts at 100 HP")
	checkEq(t, int64(b.p2HP), 70, "stage 1-1 AI has 70 HP")
	checkEq(t, int64(b.p1SP), 52, "player starts with 52 SP")
	checkEq(t, int64(len(b.p1Cards)), 2, "player dealt 2 cards")
	checkEq(t, int64(len(b.p2Cards)), 2, "AI dealt 2 cards")
	checkEq(t, int64(52-b.deckIdx), 48, "48 cards left in the shared deck")
	mustPanic(t, "second battle while active", func() { startCampaignBattle(alice, 1, 1, 101) })
}

// forceRound sets both hands to fixed cards and resets the round
// state, so a test can drive one exact round outcome.
func forceRound(b *battle, p1 []int, p2 []int) {
	b.p1Cards = p1
	b.p2Cards = p2
	b.p1Bonus = 0
	b.p2Bonus = 0
	b.p1Shield = false
	b.p2Shield = false
	b.p1Done = false
	b.p2Done = false
}

func TestRoundWinDamageX1(t *testing.T) {
	alice := address("g1bbwin1000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10}, []int{8, 9}) // 20 vs 18
	before := mustPlayer(alice).xp
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 60, "round 1 win deals 10 damage, 70 minus 10")
	checkEq(t, int64(b.p1HP), 100, "winner takes no damage")
	checkEq(t, mustPlayer(alice).xp, before+10, "round win pays 10 XP")
	checkEq(t, int64(mustPlayer(alice).roundWins), 1, "round win counted")
	checkEq(t, int64(b.round), 2, "next round starts")
	checkEq(t, int64(len(b.p1Cards)), 2, "new hands dealt for round 2")
}

func TestRoundLossDamage(t *testing.T) {
	alice := address("g1bblose000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{8, 9}, []int{9, 10}) // 18 vs 20
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 90, "round 1 loss takes 10 damage")
	checkEq(t, int64(b.p2HP), 70, "loser deals no damage")
	checkEq(t, mustPlayer(alice).xp, 0, "round loss pays 0 XP")
}

func TestRoundDrawNoDamage(t *testing.T) {
	alice := address("g1bbdraw000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10}, []int{9, 10}) // 20 vs 20
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 100, "equal totals deal no damage")
	checkEq(t, int64(b.p2HP), 70, "equal totals deal no damage")
	checkEq(t, int64(b.round), 2, "round draw moves to the next round")
}

func TestBothBustRoundDraw(t *testing.T) {
	alice := address("g1bbbothbust00000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10, 11}, []int{9, 10, 11}) // 30 vs 30
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 100, "both bust is a round draw, no damage")
	checkEq(t, int64(b.p2HP), 70, "both bust is a round draw, no damage")
	checkEq(t, int64(b.round), 2, "both bust moves to the next round")
}

func TestDamageMultiplierGrows(t *testing.T) {
	alice := address("g1bbmult000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	// Round 1: player wins, 10 damage. Round 2: player wins, 20.
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 60, "round 1 damage is 10")
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 40, "round 2 damage is 20, total 30")
	// Round 3: player wins, 30.
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 10, "round 3 damage is 30, total 60")
	checkEq(t, int64(b.round), 4, "round 4 starts")
}

func TestPlayerBustLosesRoundAtOnce(t *testing.T) {
	alice := address("g1bbbust000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10}, []int{8, 9}) // 20 vs 18
	b.deck = []int{11}                       // queen, 10, busts
	b.deckIdx = 0
	drawCard(alice, id, 100)
	// The bust settles the round at once, and the next round is
	// already dealt, so the busted hand is gone: the HP drop and
	// the round advance prove the bust.
	checkEq(t, int64(b.p1HP), 90, "bust loses the round at once, 10 damage")
	check(t, b.status == "active", "match continues after a lost round")
	checkEq(t, int64(b.round), 2, "bust moves to the next round")
}

func TestHoldPlaysAIAndSettles(t *testing.T) {
	alice := address("g1bbhold000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{4, 5}, []int{9, 6}) // 11 vs 17, AI stands on 17
	b.deck = []int{12}
	b.deckIdx = 0
	hold(alice, id, 100)
	checkEq(t, int64(len(b.p2Cards)), 2, "AI stands on 17 and draws nothing")
	checkEq(t, int64(b.p1HP), 90, "11 loses to 17, player takes 10")
}

func TestSkillSPCosts(t *testing.T) {
	alice := address("g1bbsp00000000000000000000000")
	register(alice, 1)
	setSkills(alice, 1, 3, 5)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	playSkill(alice, id, 1, 100) // Power Surge, 10 SP
	checkEq(t, int64(b.p1SP), 42, "Power Surge costs 10 SP")
	checkEq(t, int64(b.p1Bonus), 3, "Power Surge adds 3 to the hand")
	mustPanic(t, "surge twice in one round", func() { playSkill(alice, id, 1, 100) })
	playSkill(alice, id, 3, 100) // Iron Guard, 12 SP
	checkEq(t, int64(b.p1SP), 30, "Iron Guard costs 12 SP")
	check(t, b.p1Shield, "Iron Guard is up")
	playSkill(alice, id, 5, 100) // Quick Jab, 6 SP
	checkEq(t, int64(b.p1SP), 24, "Quick Jab costs 6 SP")
	checkEq(t, int64(b.p2HP), 65, "Quick Jab deals 5 damage at once")
	mustPanic(t, "skill not in loadout", func() { playSkill(alice, id, 2, 100) })
	mustPanic(t, "skill 7", func() { playSkill(alice, id, 7, 100) })
}

func TestSkillNotEnoughSP(t *testing.T) {
	alice := address("g1bbnosp000000000000000000000")
	register(alice, 1)
	setSkills(alice, 1, 3, 4)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.p1SP = 5
	mustPanic(t, "surge with 5 SP", func() { playSkill(alice, id, 1, 100) })
	mustPanic(t, "second wind with 5 SP", func() { playSkill(alice, id, 4, 100) })
	checkEq(t, int64(b.p1SP), 5, "failed skill spends no SP")
}

func TestIronGuardHalvesDamage(t *testing.T) {
	alice := address("g1bbguard00000000000000000000")
	register(alice, 1)
	setSkills(alice, 1, 3, 5)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.round = 2
	forceRound(b, []int{8, 9}, []int{9, 10}) // 18 vs 20, round 2 damage 20
	b.p1Shield = true
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 90, "shield halves round 2 damage from 20 to 10")
}

func TestSecondWindDiscardsLowest(t *testing.T) {
	alice := address("g1bbwind00000000000000000000")
	register(alice, 1)
	setSkills(alice, 4, 5, 6)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{1, 9}, []int{8, 9}) // 2 and 10, lowest is the 2
	b.deck = []int{5}                       // 6
	b.deckIdx = 0
	playSkill(alice, id, 4, 100)
	checkEq(t, int64(len(b.p1Cards)), 2, "second wind keeps 2 cards")
	check(t, b.p1Cards[0] == 9 && b.p1Cards[1] == 5, "lowest card gone, new card drawn")
	checkEq(t, int64(b.p1SP), 38, "Second Wind costs 14 SP")
}

func TestAdrenalineHealsAndCaps(t *testing.T) {
	alice := address("g1bbadren0000000000000000000")
	register(alice, 1)
	setSkills(alice, 5, 6, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.p1HP = 95
	playSkill(alice, id, 6, 100)
	checkEq(t, int64(b.p1HP), 100, "heal caps at max HP")
	checkEq(t, int64(b.p1SP), 42, "Adrenaline costs 10 SP")
}

func TestHeavyDrawForcesOpponentCard(t *testing.T) {
	alice := address("g1bbheavy0000000000000000000")
	register(alice, 1)
	setSkills(alice, 2, 5, 6)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{4, 5}, []int{9, 6}) // AI on 17
	b.deck = []int{11}
	b.deckIdx = 0
	playSkill(alice, id, 2, 100)
	// The forced queen busts the AI, the round settles at once and
	// the next round is already dealt, so the AI hand is fresh:
	// the HP drop proves the forced bust.
	checkEq(t, int64(b.p2HP), 60, "AI busts on the forced queen, player wins the round for 10")
	checkEq(t, int64(b.round), 2, "forced bust moves to the next round")
	checkEq(t, int64(b.p1SP), 44, "Heavy Draw costs 8 SP")
}

func TestDeckExhaustionReshuffle(t *testing.T) {
	alice := address("g1bbdeck000000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.deckIdx = 52
	checkEq(t, int64(b.reshuffles), 0, "no reshuffle yet")
	c := drawFromDeck(b, 100)
	checkEq(t, int64(b.reshuffles), 1, "deck exhausted, fresh deck shuffled in")
	checkEq(t, int64(b.deckIdx), 1, "one card drawn from the fresh deck")
	check(t, c >= 0 && c < 52, "reshuffled card is in range")
}

func TestStageUnlockOnWin(t *testing.T) {
	alice := address("g1bbunlock000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.p2HP = 5
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	check(t, b.status == "finished", "match ends when AI HP hits 0")
	check(t, b.winner == alice, "player wins the match")
	checkEq(t, int64(mustPlayer(alice).cleared), 1, "clearing 1-1 unlocks 1-2")
	checkEq(t, int64(mustPlayer(alice).matchWins), 1, "match win counted")
	check(t, mustPlayer(alice).xp >= 50, "match win pays 40 XP plus at least one round win")
	id2 := startCampaignBattle(alice, 1, 2, 100)
	check(t, id2 >= 0, "stage 1-2 is open after clearing 1-1")
	mustPanic(t, "stage 1-3 still locked", func() { startCampaignBattle(alice, 1, 3, 100) })
}

func TestMatchWinAtRound10ByHP(t *testing.T) {
	alice := address("g1bbround10-000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.round = 10
	b.p1HP = 80
	b.p2HP = 70
	forceRound(b, []int{9, 10}, []int{9, 10}) // round draw, no damage
	resolveRound(b, 100)
	check(t, b.status == "finished", "match ends after round 10")
	check(t, b.winner == alice, "more HP wins at round 10")
}

func TestMatchDrawAtRound10EqualHP(t *testing.T) {
	alice := address("g1bbdraw10-000000000000000000")
	register(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.round = 10
	b.p1HP = 70
	b.p2HP = 70
	forceRound(b, []int{9, 10}, []int{9, 10})
	resolveRound(b, 100)
	check(t, b.status == "finished", "match ends after round 10")
	check(t, b.draw, "equal HP at round 10 is a draw")
	checkEq(t, mustPlayer(alice).xp, 10, "campaign draw pays 10 XP")
}

func TestMilestoneClaim(t *testing.T) {
	alice := address("g1bbmilestone000000000000000")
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
	alice := address("g1bbmileempty000000000000000")
	register(alice, 1)
	milestonePot = 5_000_000
	addXP(mustPlayer(alice), 380)
	mustPanic(t, "claim with pot below reward", func() { claimMilestone(alice, 20) })
	check(t, !mustPlayer(alice).claimed[20], "failed claim does not mark claimed")
}

func TestMilestone100UnlocksFighter11(t *testing.T) {
	alice := address("g1bbmile1000000000000000000")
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
	alice := address("g1bbunlock00000000000000000")
	register(alice, 1)
	mustPanic(t, "rare at level 1", func() { unlockFighter(alice, 4) })
	mustPanic(t, "switch to locked rare", func() { switchFighter(alice, 4) })
	addXP(mustPlayer(alice), 80) // level 5
	unlockFighter(alice, 4)
	switchFighter(alice, 4)
	checkEq(t, int64(mustPlayer(alice).fighter), 4, "switched to rare at level 5")
	mustPanic(t, "epic at level 5", func() { unlockFighter(alice, 7) })
	mustPanic(t, "legendary at level 5", func() { unlockFighter(alice, 10) })
	addXP(mustPlayer(alice), 300) // 380 total, level 20
	unlockFighter(alice, 10)
	check(t, mustPlayer(alice).unlocked[10], "legendary unlocks at level 20")
	mustPanic(t, "unknown fighter 12", func() { unlockFighter(alice, 12) })
}

// startPvPMatchForTest queues two players and returns the battle id.
func startPvPMatchForTest(t *testing.T, a, b address, tier int64, height int64) int {
	stake := chain.Coins{{"ugnot", tierStake(tier)}}
	id, _ := joinQueue(a, tier, stake, height)
	checkEq(t, int64(id), -1, "first player waits in queue")
	id, _ = joinQueue(b, tier, stake, height+1)
	check(t, id >= 0, "second player matches at once")
	return id
}

func TestPvPQueueAndMatch(t *testing.T) {
	a := address("g1bbpvpa00000000000000000000000")
	b := address("g1bbpvpb00000000000000000000000")
	register(a, 1)
	register(b, 2)
	stake := chain.Coins{{"ugnot", 1_000_000}}
	id, _ := joinQueue(a, 1, stake, 1000)
	checkEq(t, int64(id), -1, "first player waits in queue")
	mustPanic(t, "queue twice", func() { joinQueue(a, 1, stake, 1001) })
	id, _ = joinQueue(b, 1, stake, 1002)
	check(t, id >= 0, "second player matches at once")
	m := mustBattle(id)
	checkEq(t, m.pot, 2_000_000, "pot is both stakes, 2 GNOT")
	check(t, m.status == "active", "battle is active")
	checkEq(t, int64(m.p1HP), 100, "p1 starts at 100 HP")
	checkEq(t, int64(m.p2HP), 100, "p2 starts at 100 HP")
	checkEq(t, int64(m.p1SP), 52, "p1 starts with 52 SP")
	checkEq(t, int64(len(m.p1Cards)), 2, "p1 dealt 2 cards")
	checkEq(t, int64(len(m.p2Cards)), 2, "p2 dealt 2 cards")
	check(t, m.turn == a, "first in queue acts first")
	checkEq(t, m.deadline, 1002+600, "timeout is 600 blocks after the match starts")
}

func TestPvPWrongTierNoMatch(t *testing.T) {
	a := address("g1bbpvptier10000000000000000")
	b := address("g1bbpvptier20000000000000000")
	register(a, 1)
	register(b, 2)
	stake1 := chain.Coins{{"ugnot", 1_000_000}}
	stake5 := chain.Coins{{"ugnot", 5_000_000}}
	id, _ := joinQueue(a, 1, stake1, 1000)
	checkEq(t, int64(id), -1, "tier 1 waits")
	id, _ = joinQueue(b, 5, stake5, 1001)
	checkEq(t, int64(id), -1, "tier 5 does not match tier 1")
	amt, _ := leaveQueue(a)
	checkEq(t, amt, 1_000_000, "leaving the queue refunds the 1 GNOT stake")
	amt, _ = leaveQueue(b)
	checkEq(t, amt, 5_000_000, "leaving the queue refunds the 5 GNOT stake")
	mustPanic(t, "leave when not queued", func() { leaveQueue(a) })
}

func TestPvPWrongStakePanics(t *testing.T) {
	a := address("g1bbpvpstake0000000000000000")
	register(a, 1)
	mustPanic(t, "2 GNOT is not a tier", func() {
		joinQueue(a, 2, chain.Coins{{"ugnot", 2_000_000}}, 1000)
	})
	mustPanic(t, "underpaying tier 1", func() {
		joinQueue(a, 1, chain.Coins{{"ugnot", 500_000}}, 1000)
	})
}

// playPvPRound finishes one round by holding both players, then
// returns the payout list from the settling action.
func playPvPRound(t *testing.T, a, b address, id int) []payout {
	p := hold(a, id, 100)
	if p != nil {
		return p
	}
	return hold(b, id, 100)
}

func TestPvPSettlesWithFeeSplit(t *testing.T) {
	a := address("g1bbpvpfee100000000000000000")
	b := address("g1bbpvpfee200000000000000000")
	register(a, 1)
	register(b, 2)
	id := startPvPMatchForTest(t, a, b, 10, 1000)
	m := mustBattle(id)
	// Force a match win in one round: p1 at 20, p2 at 18, p2 HP 5.
	m.p2HP = 5
	forceRound(m, []int{9, 10}, []int{8, 9})
	p := playPvPRound(t, a, b, id)
	check(t, m.status == "finished", "match finished after the killing round")
	check(t, m.winner == a, "20 beats 18, p1 wins the match")
	checkEq(t, int64(len(p)), 2, "winner payout plus builder fee")
	checkEq(t, p[0].amt, 18_000_000, "winner takes 90% of the 20 GNOT pot")
	checkEq(t, p[1].amt, 2_000_000, "builder takes 10% of the pot")
	check(t, p[0].to == a, "winner payout goes to the winner")
	check(t, p[1].to == builderAddr, "fee payout goes to the builder")
	checkEq(t, int64(mustPlayer(a).pvpWins), 1, "winner has 1 PvP win")
	checkEq(t, mustPlayer(a).xp, 50, "PvP win pays 40 XP plus 10 for the round")
	checkEq(t, mustPlayer(b).xp, 10, "PvP loss pays 10 XP")
}

func TestPvPRoundWinNoMatchEnd(t *testing.T) {
	a := address("g1bbpvpround1000000000000000")
	b := address("g1bbpvpround2000000000000000")
	register(a, 1)
	register(b, 2)
	id := startPvPMatchForTest(t, a, b, 1, 1000)
	m := mustBattle(id)
	forceRound(m, []int{9, 10}, []int{8, 9})
	p := playPvPRound(t, a, b, id)
	check(t, p == nil, "round win alone pays nobody, match continues")
	check(t, m.status == "active", "match continues after a non-killing round")
	checkEq(t, int64(m.p2HP), 90, "round 1 deals 10 damage in PvP too")
	checkEq(t, int64(m.round), 2, "round 2 starts")
	checkEq(t, mustPlayer(a).xp, 10, "round win pays 10 XP in PvP too")
	check(t, m.turn == b, "round 2 first turn alternates to p2")
}

func TestPvPTieRefundsNoFee(t *testing.T) {
	a := address("g1bbpvptie100000000000000000")
	b := address("g1bbpvptie200000000000000000")
	register(a, 1)
	register(b, 2)
	id := startPvPMatchForTest(t, a, b, 5, 1000)
	m := mustBattle(id)
	// Force a draw at round 10 with equal HP.
	m.round = 10
	m.p1HP = 50
	m.p2HP = 50
	forceRound(m, []int{9, 10}, []int{9, 10})
	p := playPvPRound(t, a, b, id)
	check(t, m.status == "finished", "draw match finished")
	check(t, m.draw, "equal HP at round 10 is a draw")
	checkEq(t, int64(len(p)), 2, "draw refunds both players")
	checkEq(t, p[0].amt, 5_000_000, "p1 refunded in full")
	checkEq(t, p[1].amt, 5_000_000, "p2 refunded in full")
	checkEq(t, mustPlayer(a).xp, 10, "draw pays 10 XP each")
	checkEq(t, mustPlayer(b).xp, 10, "draw pays 10 XP each")
}

func TestPvPTimeoutForfeit(t *testing.T) {
	a := address("g1bbpvptime10000000000000000")
	b := address("g1bbpvptime20000000000000000")
	register(a, 1)
	register(b, 2)
	id := startPvPMatchForTest(t, a, b, 1, 1000)
	m := mustBattle(id)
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
	a := address("g1bbpvpturn10000000000000000")
	b := address("g1bbpvpturn20000000000000000")
	register(a, 1)
	register(b, 2)
	id := startPvPMatchForTest(t, a, b, 1, 1000)
	mustPanic(t, "p2 draws first", func() { drawCard(b, id, 100) })
	mustPanic(t, "p2 holds first", func() { hold(b, id, 100) })
	mustPanic(t, "p2 skills first", func() { playSkill(b, id, 1, 100) })
}

func TestLeaderboard(t *testing.T) {
	a := address("g1bbleada000000000000000000000")
	b := address("g1bbleadb000000000000000000000")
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
	alice := address("g1bbrender000000000000000000")
	register(alice, 3)
	addXP(mustPlayer(alice), 50)
	out := Render("g1bbrender000000000000000000")
	check(t, strings.Contains(out, "LEVEL 3"), "render shows level 3 for 50 XP")
	check(t, strings.Contains(out, "XP 50"), "render shows 50 XP")
	check(t, strings.Contains(out, "FIGHTER 3"), "render shows fighter 3")
	check(t, strings.Contains(out, "PROGRESS 0"), "render shows 0 stages cleared")
	fighters := Render("fighters/g1bbrender000000000000000000")
	check(t, strings.Contains(fighters, "FIGHTER 1 Daichi Mori Common 1"), "fighters render lists Daichi unlocked")
	check(t, strings.Contains(fighters, "FIGHTER 11 Renji Aozora Epic 0"), "fighters render lists fighter 11 locked")
	check(t, strings.Contains(fighters, "FIGHTER 10 Sora Amakaze Legendary 0"), "fighters render lists Sora locked")
	miles := Render("milestones/g1bbrender000000000000000000")
	check(t, strings.Contains(miles, "MILESTONE 20 10000000 0 0"), "milestones render lists level 20 unpaid")
	lb := Render("leaderboard")
	check(t, strings.Contains(lb, "LEADER"), "leaderboard render has rows")
	zones := Render("zones")
	check(t, strings.Contains(zones, "ZONE 1 Dust Circuit 9"), "zones render lists Dust Circuit")
	check(t, strings.Contains(zones, "ZONE 6 Midnight Bazaar 9"), "zones render lists Midnight Bazaar")
	skills := Render("skills/g1bbrender000000000000000000")
	check(t, strings.Contains(skills, "SKILLS 1 2 3"), "skills render lists the default loadout")
	check(t, strings.Contains(skills, "SKILLDEF 1 PowerSurge 10"), "skills render lists Power Surge")
	prog := Render("progress/g1bbrender000000000000000000")
	check(t, strings.Contains(prog, "PROGRESS 0"), "progress render shows 0 cleared")
	id := startCampaignBattle(alice, 1, 1, 100)
	b := Render("battle/" + strconv.Itoa(id))
	check(t, strings.Contains(b, "BATTLE"), "battle render shows the battle")
	check(t, strings.Contains(b, "campaign active 1"), "battle render shows campaign round 1")
	mb := Render("mybattle/g1bbrender000000000000000000")
	check(t, strings.Contains(mb, "BATTLE"), "mybattle render shows the active battle")
}
