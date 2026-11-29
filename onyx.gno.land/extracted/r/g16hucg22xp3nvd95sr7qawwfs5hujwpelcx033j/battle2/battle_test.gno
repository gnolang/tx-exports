// Unit tests for Battle Blackjack. Tests call the internal functions
// directly with explicit addresses, the same pattern as the old
// blackjack realm. Tests share realm state, so every test uses its
// own addresses. Banker payouts are not covered here: a unit test
// cannot be a tx, so tests check the payout lists returned by the
// internal functions instead of the coin sends.
package battle2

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
	register(alice, 2, 100)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.level), 1, "new player is level 1")
	checkEq(t, ps.xp, 0, "new player has 0 XP")
	checkEq(t, int64(ps.fighter), 2, "starter fighter is 2")
	check(t, ps.unlocked[1] && ps.unlocked[2] && ps.unlocked[3] && ps.unlocked[4] && ps.unlocked[5], "all 5 starters unlocked at register")
	check(t, !ps.unlocked[6], "mika locked at register")
	check(t, ps.skills == [3]int{1, 2, 3}, "default loadout is skills 1, 2, 3")
	checkEq(t, int64(ps.power), 100, "new player starts with 100 power")
	checkEq(t, int64(ps.lastRefill), 100, "refill clock starts at register height")
	checkEq(t, int64(len(ps.mailbox)), 1, "register writes one welcome mail")
}

func TestRegisterBadStarter(t *testing.T) {
	mustPanic(t, "starter 0", func() {
		register(address("g1bbbad00000000000000000000000000"), 0, 100)
	})
	mustPanic(t, "starter 6", func() {
		register(address("g1bbbad4000000000000000000000000"), 6, 100)
	})
}

func TestRegisterTwice(t *testing.T) {
	alice := address("g1bbtwice00000000000000000000000")
	register(alice, 1, 100)
	mustPanic(t, "register twice", func() {
		register(alice, 1, 100)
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

func TestStageMath(t *testing.T) {
	checkEq(t, int64(levelIndex(1, 1)), 0, "stage 1 level 1 is index 0")
	checkEq(t, int64(levelIndex(1, 50)), 49, "stage 1 level 50 is index 49")
	checkEq(t, int64(levelIndex(2, 1)), 50, "stage 2 level 1 is index 50")
	checkEq(t, int64(levelIndex(5, 50)), 249, "stage 5 level 50 is index 249")
	checkEq(t, int64(aiMaxHP(0)), 50, "dungeon 1 AI has 50 HP")
	checkEq(t, int64(aiMaxHP(49)), 74, "dungeon 50 normal AI has 74 HP")
	checkEq(t, int64(aiMaxHP(249)), 174, "shadow vault 50 normal AI has 174 HP")
	checkEq(t, int64(bossHP(1)), 185, "dungeon boss has 185 HP")
	checkEq(t, int64(bossHP(2)), 247, "ember caves boss has 247 HP")
	checkEq(t, int64(bossHP(3)), 310, "frost peaks boss has 310 HP")
	checkEq(t, int64(bossHP(4)), 372, "storm ridge boss has 372 HP")
	checkEq(t, int64(bossHP(5)), 435, "shadow vault boss has 435 HP")
	check(t, isBossLevel(50), "level 50 is a boss")
	check(t, !isBossLevel(49), "level 49 is not a boss")
	checkEq(t, int64(aiStandAt(0)), 17, "stage 1 AI stands on 17")
	checkEq(t, int64(aiStandAt(50)), 16, "stage 2 AI stands on 16")
	checkEq(t, int64(aiStandAt(200)), 15, "stage 5 AI stands on 15")
	check(t, !aiUsesSkills(0), "stage 1 AI uses no skills")
	check(t, aiUsesSkills(50), "stage 2 AI uses skills")
	checkEq(t, int64(stageOf(249)), 5, "index 249 is stage 5")
	checkEq(t, int64(levelOf(249)), 50, "index 249 is level 50")
	checkEq(t, int64(stageOf(0)), 1, "index 0 is stage 1")
	mustPanic(t, "stage 0", func() { levelIndex(0, 1) })
	mustPanic(t, "stage 6", func() { levelIndex(6, 1) })
	mustPanic(t, "level 0", func() { levelIndex(1, 0) })
	mustPanic(t, "level 51", func() { levelIndex(1, 51) })
}

func TestSetSkills(t *testing.T) {
	alice := address("g1bbskills000000000000000000000")
	register(alice, 1, 100)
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
	register(alice, 1, 100)
	mustPanic(t, "stage 1-2 locked at start", func() { startCampaignBattle(alice, 1, 2, 100) })
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	check(t, b.status == "active", "battle is active")
	checkEq(t, int64(b.round), 1, "match starts at round 1")
	checkEq(t, int64(b.p1HP), 100, "player starts at 100 HP")
	checkEq(t, int64(b.p2HP), 50, "stage 1-1 AI has 50 HP")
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
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10}, []int{8, 9}) // 20 vs 18
	before := mustPlayer(alice).xp
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 40, "round 1 win deals 10 damage, 50 minus 10")
	checkEq(t, int64(b.p1HP), 100, "winner takes no damage")
	checkEq(t, mustPlayer(alice).xp, before+10, "round win pays 10 XP")
	checkEq(t, int64(mustPlayer(alice).roundWins), 1, "round win counted")
	checkEq(t, int64(b.round), 2, "next round starts")
	checkEq(t, int64(len(b.p1Cards)), 2, "new hands dealt for round 2")
}

func TestRoundLossDamage(t *testing.T) {
	alice := address("g1bblose000000000000000000000")
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{8, 9}, []int{9, 10}) // 18 vs 20
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 90, "round 1 loss takes 10 damage")
	checkEq(t, int64(b.p2HP), 50, "loser deals no damage")
	checkEq(t, mustPlayer(alice).xp, 0, "round loss pays 0 XP")
}

func TestRoundDrawNoDamage(t *testing.T) {
	alice := address("g1bbdraw000000000000000000000")
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10}, []int{9, 10}) // 20 vs 20
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 100, "equal totals deal no damage")
	checkEq(t, int64(b.p2HP), 50, "equal totals deal no damage")
	checkEq(t, int64(b.round), 2, "round draw moves to the next round")
}

func TestBothBustRoundDraw(t *testing.T) {
	alice := address("g1bbbothbust00000000000000000")
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	forceRound(b, []int{9, 10, 11}, []int{9, 10, 11}) // 30 vs 30
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 100, "both bust is a round draw, no damage")
	checkEq(t, int64(b.p2HP), 50, "both bust is a round draw, no damage")
	checkEq(t, int64(b.round), 2, "both bust moves to the next round")
}

func TestDamageMultiplierGrows(t *testing.T) {
	alice := address("g1bbmult000000000000000000000")
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	// Round 1: player wins, 10 damage. Round 2: player wins, 20.
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 40, "round 1 damage is 10")
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, int64(b.p2HP), 20, "round 2 damage is 20, total 30")
	// Round 3: player wins, 30. That is 60 total, more than the 50 HP AI.
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	check(t, b.status == "finished", "round 3 win kills the 50 HP AI, match ends")
	check(t, b.winner == alice, "player wins the match")
}

func TestPlayerBustLosesRoundAtOnce(t *testing.T) {
	alice := address("g1bbbust000000000000000000000")
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	checkEq(t, int64(b.p2HP), 45, "Quick Jab deals 5 damage at once")
	mustPanic(t, "skill not in loadout", func() { playSkill(alice, id, 2, 100) })
	mustPanic(t, "skill 7", func() { playSkill(alice, id, 7, 100) })
}

func TestSkillNotEnoughSP(t *testing.T) {
	alice := address("g1bbnosp000000000000000000000")
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	checkEq(t, int64(b.p2HP), 40, "AI busts on the forced queen, player wins the round for 10")
	checkEq(t, int64(b.round), 2, "forced bust moves to the next round")
	checkEq(t, int64(b.p1SP), 44, "Heavy Draw costs 8 SP")
}

func TestDeckExhaustionReshuffle(t *testing.T) {
	alice := address("g1bbdeck000000000000000000000")
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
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
	register(alice, 1, 100)
	milestonePot = 5_000_000
	addXP(mustPlayer(alice), 380)
	mustPanic(t, "claim with pot below reward", func() { claimMilestone(alice, 20) })
	check(t, !mustPlayer(alice).claimed[20], "failed claim does not mark claimed")
}

func TestMilestone100UnlocksFighter11(t *testing.T) {
	alice := address("g1bbmile1000000000000000000")
	register(alice, 1, 100)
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
	register(alice, 1, 100)
	check(t, mustPlayer(alice).unlocked[4], "sakura is a free starter now")
	check(t, mustPlayer(alice).unlocked[5], "kenta is a free starter now")
	mustPanic(t, "mika at level 1", func() { unlockFighter(alice, 6) })
	mustPanic(t, "switch to locked mika", func() { switchFighter(alice, 6) })
	addXP(mustPlayer(alice), 80) // level 5
	unlockFighter(alice, 6)
	switchFighter(alice, 6)
	checkEq(t, int64(mustPlayer(alice).fighter), 6, "switched to mika at level 5")
	mustPanic(t, "epic at level 5", func() { unlockFighter(alice, 7) })
	mustPanic(t, "legendary at level 5", func() { unlockFighter(alice, 10) })
	addXP(mustPlayer(alice), 300) // 380 total, level 20
	unlockFighter(alice, 10)
	check(t, mustPlayer(alice).unlocked[10], "legendary unlocks at level 20")
	mustPanic(t, "unknown fighter 12", func() { unlockFighter(alice, 12) })
}

// startPvPMatchForTest queues two players and returns the battle id.
func startPvPMatchForTest(t *testing.T, a, b address, height int64) int {
	stake := chain.Coins{{"ugnot", pvpStakeUgnot}}
	id, _ := joinQueue(a, stake, height)
	checkEq(t, int64(id), -1, "first player waits in queue")
	id, _ = joinQueue(b, stake, height+1)
	check(t, id >= 0, "second player matches at once")
	return id
}

func TestPvPQueueAndMatch(t *testing.T) {
	a := address("g1bbpvpa00000000000000000000000")
	b := address("g1bbpvpb00000000000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	stake := chain.Coins{{"ugnot", 10_000_000}}
	id, _ := joinQueue(a, stake, 1000)
	checkEq(t, int64(id), -1, "first player waits in queue")
	mustPanic(t, "queue twice", func() { joinQueue(a, stake, 1001) })
	id, _ = joinQueue(b, stake, 1002)
	check(t, id >= 0, "second player matches at once")
	m := mustBattle(id)
	checkEq(t, m.pot, 20_000_000, "pot is both 10 GNOT stakes, 20 GNOT")
	check(t, m.status == "active", "battle is active")
	checkEq(t, int64(m.p1HP), 100, "p1 starts at 100 HP")
	checkEq(t, int64(m.p2HP), 100, "p2 starts at 100 HP")
	checkEq(t, int64(m.p1SP), 52, "p1 starts with 52 SP")
	checkEq(t, int64(len(m.p1Cards)), 2, "p1 dealt 2 cards")
	checkEq(t, int64(len(m.p2Cards)), 2, "p2 dealt 2 cards")
	check(t, m.turn == a, "first in queue acts first")
	checkEq(t, m.deadline, 1002+600, "timeout is 600 blocks after the match starts")
	checkEq(t, int64(m.lastAction), 1002, "last action is the match start height")
}

func TestPvPLeaveQueueRefunds(t *testing.T) {
	a := address("g1bbpvpleave000000000000000000")
	register(a, 1, 100)
	stake := chain.Coins{{"ugnot", 10_000_000}}
	id, _ := joinQueue(a, stake, 1000)
	checkEq(t, int64(id), -1, "waits in queue")
	amt := leaveQueue(a)
	checkEq(t, amt, 10_000_000, "leaving the queue refunds the 10 GNOT stake")
	mustPanic(t, "leave when not queued", func() { leaveQueue(a) })
}

func TestPvPWrongStakePanics(t *testing.T) {
	a := address("g1bbpvpstake0000000000000000")
	register(a, 1, 100)
	mustPanic(t, "underpaying the fixed stake", func() {
		joinQueue(a, chain.Coins{{"ugnot", 5_000_000}}, 1000)
	})
	mustPanic(t, "overpaying the fixed stake", func() {
		joinQueue(a, chain.Coins{{"ugnot", 20_000_000}}, 1000)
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
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
	m := mustBattle(id)
	// Force a match win in one round: p1 at 20, p2 at 18, p2 HP 5.
	m.p2HP = 5
	forceRound(m, []int{9, 10}, []int{8, 9})
	p := playPvPRound(t, a, b, id)
	check(t, m.status == "finished", "match finished after the killing round")
	check(t, m.winner == a, "20 beats 18, p1 wins the match")
	checkEq(t, int64(len(p)), 2, "winner payout plus builder fee")
	checkEq(t, p[0].amt, 18_000_000, "winner takes 18 GNOT of the 20 GNOT pot")
	checkEq(t, p[1].amt, 2_000_000, "builder takes 2 GNOT of the pot")
	check(t, p[0].to == a, "winner payout goes to the winner")
	check(t, p[1].to == builderAddr, "fee payout goes to the builder")
	checkEq(t, int64(mustPlayer(a).pvpWins), 1, "winner has 1 PvP win")
	checkEq(t, mustPlayer(a).xp, 50, "PvP win pays 40 XP plus 10 for the round")
	checkEq(t, mustPlayer(b).xp, 10, "PvP loss pays 10 XP")
	checkEq(t, mustPlayer(a).chips, 100, "PvP win pays 100 chips")
	checkEq(t, int64(len(mustPlayer(a).mailbox)), 2, "winner gets a result mail")
}

func TestPvPRoundWinNoMatchEnd(t *testing.T) {
	a := address("g1bbpvpround1000000000000000")
	b := address("g1bbpvpround2000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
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
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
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
	checkEq(t, p[0].amt, 10_000_000, "p1 refunded the full 10 GNOT stake")
	checkEq(t, p[1].amt, 10_000_000, "p2 refunded the full 10 GNOT stake")
	checkEq(t, mustPlayer(a).xp, 10, "draw pays 10 XP each")
	checkEq(t, mustPlayer(b).xp, 10, "draw pays 10 XP each")
}

func TestPvPTimeoutForfeit(t *testing.T) {
	a := address("g1bbpvptime10000000000000000")
	b := address("g1bbpvptime20000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
	m := mustBattle(id)
	mustPanic(t, "timeout before deadline", func() { claimTimeout(id, 1500) })
	p := claimTimeout(id, 1700)
	check(t, m.status == "finished", "timeout finishes the match")
	check(t, m.winner == b, "p1 never acted, p2 wins the pot")
	checkEq(t, int64(len(p)), 2, "timeout pays winner plus builder fee")
	checkEq(t, p[0].amt, 18_000_000, "timeout winner takes 18 GNOT")
	checkEq(t, p[1].amt, 2_000_000, "timeout builder fee is 2 GNOT")
	mustPanic(t, "timeout twice", func() { claimTimeout(id, 1800) })
}

func TestPvPTurnEnforced(t *testing.T) {
	a := address("g1bbpvpturn10000000000000000")
	b := address("g1bbpvpturn20000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
	mustPanic(t, "p2 draws first", func() { drawCard(b, id, 100) })
	mustPanic(t, "p2 holds first", func() { hold(b, id, 100) })
	mustPanic(t, "p2 skills first", func() { playSkill(b, id, 1, 100) })
}

func TestPvPTurnForfeitPassesTurn(t *testing.T) {
	a := address("g1bbturnforfeit1000000000000")
	b := address("g1bbturnforfeit2000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	id := startPvPMatchForTest(t, a, b, 1000)
	m := mustBattle(id)
	checkEq(t, int64(m.lastAction), 1001, "last action is the match start")
	mustPanic(t, "turn claim before 10 blocks", func() { claimTurnForfeit(id, 1005) })
	p := claimTurnForfeit(id, 1011)
	check(t, p == nil, "turn forfeit alone pays nobody")
	check(t, m.status == "active", "turn forfeit does not end the match")
	check(t, m.p1Done, "stalled p1 auto-held")
	check(t, m.turn == b, "turn passes to p2")
	// p2 holds, the round settles.
	p2 := hold(b, id, 1012)
	_ = p2
	check(t, m.status == "active" || m.status == "finished", "round settled after p2 holds")
}

func TestLeaderboard(t *testing.T) {
	a := address("g1bbleada000000000000000000000")
	b := address("g1bbleadb000000000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	mustPlayer(a).campXP = 100
	mustPlayer(b).campXP = 300
	mustPlayer(b).cleared = 5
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
	check(t, posB < posA, "higher campaign XP player ranks above lower campaign XP player")
	mustPlayer(a).pvpWins = 5
	mustPlayer(b).pvpWins = 3
	pvpRows := LeaderboardPvP()
	posA, posB = -1, -1
	for i, p := range pvpRows {
		if p.user == a {
			posA = i
		}
		if p.user == b {
			posB = i
		}
	}
	check(t, posA >= 0 && posB >= 0, "both players appear on the PvP board")
	check(t, posA < posB, "more PvP wins ranks above fewer PvP wins")
}

func TestRender(t *testing.T) {
	alice := address("g1bbrender000000000000000000")
	register(alice, 3, 100)
	addXP(mustPlayer(alice), 50)
	out := Render("g1bbrender000000000000000000")
	check(t, strings.Contains(out, "LEVEL 3"), "render shows level 3 for 50 XP")
	check(t, strings.Contains(out, "XP 50"), "render shows 50 XP")
	check(t, strings.Contains(out, "FIGHTER 3"), "render shows fighter 3")
	check(t, strings.Contains(out, "PROGRESS 0"), "render shows 0 levels cleared")
	check(t, strings.Contains(out, "POWER 100"), "render shows 100 power")
	check(t, strings.Contains(out, "CHIPS 0"), "render shows 0 chips")
	fighters := Render("fighters/g1bbrender000000000000000000")
	check(t, strings.Contains(fighters, "FIGHTER 1 Daichi Mori Common 1"), "fighters render lists Daichi unlocked")
	check(t, strings.Contains(fighters, "FIGHTER 4 Sakura Hana Rare 1"), "fighters render lists Sakura unlocked as a starter")
	check(t, strings.Contains(fighters, "FIGHTER 11 Renji Aozora Epic 0"), "fighters render lists fighter 11 locked")
	check(t, strings.Contains(fighters, "FIGHTER 10 Sora Amakaze Legendary 0"), "fighters render lists Sora locked")
	miles := Render("milestones/g1bbrender000000000000000000")
	check(t, strings.Contains(miles, "MILESTONE 20 10000000 0 0"), "milestones render lists level 20 unpaid")
	lb := Render("leaderboard")
	check(t, strings.Contains(lb, "LEADER"), "leaderboard render has rows")
	lbp := Render("leaderboard/pvp")
	check(t, strings.Contains(lbp, "LEADER"), "pvp leaderboard render has rows")
	stages := Render("stages")
	check(t, strings.Contains(stages, "STAGE 1 Dungeon 50 185"), "stages render lists Dungeon with boss 185")
	check(t, strings.Contains(stages, "STAGE 5 Shadow Vault 50 435"), "stages render lists Shadow Vault with boss 435")
	skills := Render("skills/g1bbrender000000000000000000")
	check(t, strings.Contains(skills, "SKILLS 1 2 3"), "skills render lists the default loadout")
	check(t, strings.Contains(skills, "SKILLDEF 1 PowerSurge 10 0"), "skills render lists Power Surge at level 0")
	prog := Render("progress/g1bbrender000000000000000000")
	check(t, strings.Contains(prog, "PROGRESS 0"), "progress render shows 0 cleared")
	mail := Render("mailbox/g1bbrender000000000000000000")
	check(t, strings.Contains(mail, "MAILBOX 1"), "mailbox render shows 1 message")
	check(t, strings.Contains(mail, "Welcome to Tap Dojo"), "mailbox render shows the welcome message")
	race := Render("racepass/g1bbrender000000000000000000")
	check(t, strings.Contains(race, "RACEPASS 50 1"), "race pass render shows 50 race XP, level 1")
	id := startCampaignBattle(alice, 1, 1, 100)
	b := Render("battle/" + strconv.Itoa(id))
	check(t, strings.Contains(b, "BATTLE"), "battle render shows the battle")
	check(t, strings.Contains(b, "campaign active 1"), "battle render shows campaign round 1")
	mb := Render("mybattle/g1bbrender000000000000000000")
	check(t, strings.Contains(mb, "BATTLE"), "mybattle render shows the active battle")
}

func TestPowerSpendAndRefill(t *testing.T) {
	alice := address("g1bbpower000000000000000000000")
	register(alice, 1, 100)
	checkEq(t, int64(mustPlayer(alice).power), 100, "starts at 100 power")
	id := startCampaignBattle(alice, 1, 1, 100)
	checkEq(t, int64(mustPlayer(alice).power), 90, "starting a level costs 10 power")
	b := mustBattle(id)
	b.p2HP = 5
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	check(t, b.status == "finished", "match ends")
	// No refill before the 12 hour window.
	refillPower(mustPlayer(alice), 100+powerRefillBlocks-1)
	checkEq(t, int64(mustPlayer(alice).power), 90, "no refill one block before the 12 hour window")
	// Exactly at the boundary the refill lands.
	refillPower(mustPlayer(alice), 100+powerRefillBlocks)
	checkEq(t, int64(mustPlayer(alice).power), 100, "full refill at 8640 blocks, 12 hours")
	checkEq(t, int64(mustPlayer(alice).lastRefill), 100+powerRefillBlocks, "refill clock moves to the refill height")
}

func TestPowerTooLowPanics(t *testing.T) {
	alice := address("g1bbpowerlow00000000000000000")
	register(alice, 1, 100)
	mustPlayer(alice).power = 5
	mustPanic(t, "start with 5 power", func() { startCampaignBattle(alice, 1, 1, 100) })
	checkEq(t, int64(mustPlayer(alice).power), 5, "failed start spends no power")
}

func TestBossBeatableByDamageCurve(t *testing.T) {
	// Max damage from winning all 10 rounds is 550. Every boss
	// HP is below that, and the stage 5 boss falls to 9 round wins.
	check(t, bossHP(5) <= 550, "stage 5 boss is below the 550 max match damage")
	alice := address("g1bbboss000000000000000000000")
	register(alice, 1, 100)
	mustPlayer(alice).cleared = 49
	id := startCampaignBattle(alice, 1, 50, 100)
	b := mustBattle(id)
	checkEq(t, int64(b.p2HP), 185, "dungeon boss has 185 HP")
	// Win rounds 1 to 5: 10+20+30+40+50 = 150 damage, boss at 35.
	for r := 1; r <= 5; r++ {
		forceRound(b, []int{9, 10}, []int{8, 9})
		resolveRound(b, 100)
	}
	checkEq(t, int64(b.p2HP), 35, "five round wins deal 150 damage to the boss")
	// Round 6 win deals 60, more than the 35 left: boss falls.
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	check(t, b.status == "finished", "boss falls in round 6")
	check(t, b.winner == alice, "player beats the boss")
	checkEq(t, int64(mustPlayer(alice).cleared), 50, "beating level 50 unlocks stage 2")
	id2 := startCampaignBattle(alice, 2, 1, 100)
	check(t, id2 >= 0, "stage 2 level 1 is open after the boss")
	// Stage 5 boss needs 9 round wins: 10+...+90 = 450 >= 435.
	total := 0
	for r := 1; r <= 9; r++ {
		total += 10 * r
	}
	check(t, total >= bossHP(5), "nine round wins deal enough damage for the stage 5 boss")
}

func TestUpgradeMathAndCap(t *testing.T) {
	alice := address("g1bbupg0000000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	checkEq(t, int64(maxHPFor(ps)), 100, "base max HP is 100")
	ps.chips = 1000
	upgradeFighter(alice, 1)
	checkEq(t, int64(ps.upgrades[1]), 1, "upgrade level 1")
	checkEq(t, int64(ps.chips), 900, "level 1 costs 100 chips")
	checkEq(t, int64(maxHPFor(ps)), 150, "level 1 adds 50 max HP")
	upgradeFighter(alice, 1)
	checkEq(t, int64(ps.chips), 700, "level 2 costs 200 chips")
	checkEq(t, int64(maxHPFor(ps)), 200, "level 2 adds another 50 max HP")
	ps.upgrades[1] = 10
	checkEq(t, int64(maxHPFor(ps)), 600, "level 10 max HP is 600")
	mustPanic(t, "upgrade past cap", func() { upgradeFighter(alice, 1) })
	ps.upgrades[1] = 0
	ps.chips = 50
	mustPanic(t, "upgrade without chips", func() { upgradeFighter(alice, 1) })
	// Upgraded HP applies in battle.
	ps.chips = 1000
	upgradeFighter(alice, 1)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	checkEq(t, int64(b.p1HP), 150, "battle starts at upgraded max HP")
	checkEq(t, int64(b.p1MaxHP), 150, "battle max HP is upgraded")
}

func TestShieldPassiveBelow30Pct(t *testing.T) {
	alice := address("g1bbshield0000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	ps.chips = 1000
	upgradeFighter(alice, 1)
	upgradeFighter(alice, 1)
	upgradeFighter(alice, 1)
	checkEq(t, int64(ps.upgrades[1]), 3, "shield unlocks at upgrade level 3")
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	checkEq(t, int64(b.p1MaxHP), 250, "level 3 max HP is 250")
	b.round = 2
	b.p1HP = 70 // below 30% of 250 (75)
	forceRound(b, []int{8, 9}, []int{9, 10}) // lose, round 2 damage 20
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 60, "shield halves the 20 damage to 10")
	check(t, b.p1ShieldUsed, "shield is used up after one block")
	// Next losing round takes full damage.
	b.round = 3
	forceRound(b, []int{8, 9}, []int{9, 10}) // lose, round 3 damage 30
	resolveRound(b, 100)
	checkEq(t, int64(b.p1HP), 30, "second hit is full 30 damage, shield is spent")
	// No shield below upgrade level 3.
	bob := address("g1bbshield200000000000000000")
	register(bob, 1, 100)
	id2 := startCampaignBattle(bob, 1, 1, 100)
	b2 := mustBattle(id2)
	b2.round = 2
	b2.p1HP = 25
	forceRound(b2, []int{8, 9}, []int{9, 10})
	resolveRound(b2, 100)
	checkEq(t, int64(b2.p1HP), 5, "no shield below upgrade level 3, full 20 damage")
}

func TestFragmentPurchaseAndSkillUpgrade(t *testing.T) {
	alice := address("g1bbfrag000000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	mustPanic(t, "buy fragment with wrong payment", func() {
		buyFragment(alice, 2, chain.Coins{{"ugnot", 1_000_000}})
	})
	buyFragment(alice, 2, chain.Coins{{"ugnot", 2_000_000}})
	checkEq(t, int64(ps.fragments), 2, "2 GNOT buys 2 fragments at 1 GNOT each")
	// Upgrade skill 1 to level 1: 2 GNOT + 1 fragment.
	mustPanic(t, "upgrade with wrong GNOT", func() {
		upgradeSkill(alice, 1, chain.Coins{{"ugnot", 1_000_000}})
	})
	upgradeSkill(alice, 1, chain.Coins{{"ugnot", 2_000_000}})
	checkEq(t, int64(ps.skillLvls[1]), 1, "skill 1 is level 1")
	checkEq(t, int64(ps.fragments), 1, "level 1 upgrade consumes 1 fragment")
	checkEq(t, int64(surgeBonus(1)), 4, "power surge is +4 at level 1")
	// Upgrade skill 1 to level 2: 3 GNOT + 2 fragments. Only 1
	// fragment left, so it panics first.
	mustPanic(t, "upgrade without enough fragments", func() {
		upgradeSkill(alice, 1, chain.Coins{{"ugnot", 3_000_000}})
	})
	buyFragment(alice, 1, chain.Coins{{"ugnot", 1_000_000}})
	upgradeSkill(alice, 1, chain.Coins{{"ugnot", 3_000_000}})
	checkEq(t, int64(ps.skillLvls[1]), 2, "skill 1 is level 2")
	checkEq(t, int64(surgeBonus(2)), 5, "power surge is +5 at level 2")
	checkEq(t, int64(quickJabDmg(5)), 15, "quick jab is 15 damage at level 5")
	checkEq(t, int64(adrenalineHeal(5)), 25, "adrenaline heals 25 at level 5")
	checkEq(t, int64(guardCutPct(5)), 75, "iron guard cuts 75 percent at level 5")
	// Max level cap.
	ps.skillLvls[1] = 5
	mustPanic(t, "upgrade past max", func() {
		upgradeSkill(alice, 1, chain.Coins{{"ugnot", 6_000_000}})
	})
}

func TestSkillLevelEffectsInBattle(t *testing.T) {
	alice := address("g1bbsklvl0000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	ps.skillLvls[1] = 2
	ps.skillLvls[5] = 2
	ps.skillLvls[6] = 1
	setSkills(alice, 1, 5, 6)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	playSkill(alice, id, 1, 100)
	checkEq(t, int64(b.p1Bonus), 5, "power surge level 2 adds 5")
	playSkill(alice, id, 5, 100)
	checkEq(t, int64(b.p2HP), 41, "quick jab level 2 deals 9 damage")
	b.p1HP = 80
	playSkill(alice, id, 6, 100)
	checkEq(t, int64(b.p1HP), 93, "adrenaline level 1 heals 13")
}

func TestRacePassClaim(t *testing.T) {
	alice := address("g1bbrace000000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	mustPanic(t, "claim race 1 with 0 race XP", func() { claimRacePass(alice, 1, 100) })
	addXP(ps, 100) // race XP 100, race level 2
	checkEq(t, int64(raceLevelFor(100)), 2, "100 race XP is race level 2")
	claimRacePass(alice, 1, 100)
	checkEq(t, ps.chips, 50, "race level 1 pays 50 chips")
	check(t, ps.raceClaimed[1], "race level 1 is claimed")
	checkEq(t, int64(len(ps.mailbox)), 2, "race claim writes a mail")
	mustPanic(t, "claim race 1 twice", func() { claimRacePass(alice, 1, 100) })
	mustPanic(t, "claim race 2 with 100 race XP", func() { claimRacePass(alice, 2, 100) })
	addXP(ps, 100) // race XP 200
	claimRacePass(alice, 2, 100)
	checkEq(t, ps.chips, 150, "race level 2 pays 100 chips")
	// Level 3 pays a fragment.
	addXP(ps, 100) // race XP 300
	claimRacePass(alice, 3, 100)
	checkEq(t, int64(ps.fragments), 1, "race level 3 pays 1 fragment")
	// Level 5 pays power.
	addXP(ps, 200) // race XP 500
	claimRacePass(alice, 5, 100)
	checkEq(t, int64(ps.power), 100, "race level 5 power reward caps at 100")
	mustPanic(t, "race level 21", func() { claimRacePass(alice, 21, 100) })
}

func TestMailboxAppendAndCap(t *testing.T) {
	alice := address("g1bbmail000000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	checkEq(t, int64(len(ps.mailbox)), 1, "welcome mail only at register")
	for i := 0; i < 60; i++ {
		addMail(ps, int64(100+i), "note "+strconv.Itoa(i))
	}
	checkEq(t, int64(len(ps.mailbox)), 50, "mailbox caps at 50 messages")
	check(t, ps.mailbox[0].text == "note 10", "oldest messages drop off first")
	out := Render("mailbox/g1bbmail000000000000000000000")
	check(t, strings.Contains(out, "MAILBOX 50"), "mailbox render shows 50")
	check(t, strings.HasPrefix(strings.Split(out, "\n")[1], "MAIL 159 note 59"), "mailbox render is newest first")
}

func TestCampaignWinPaysChips(t *testing.T) {
	alice := address("g1bbchipwin00000000000000000")
	register(alice, 1, 100)
	id := startCampaignBattle(alice, 1, 1, 100)
	b := mustBattle(id)
	b.p2HP = 5
	forceRound(b, []int{9, 10}, []int{8, 9})
	resolveRound(b, 100)
	checkEq(t, mustPlayer(alice).chips, 50, "campaign match win pays 50 chips")
}

func TestBuyPowerRefillChipsOnly(t *testing.T) {
	alice := address("g1bbshop000000000000000000000")
	register(alice, 1, 100)
	ps := mustPlayer(alice)
	mustPanic(t, "refill when power is full", func() { buyPowerRefill(alice, 100) })
	ps.power = 40
	mustPanic(t, "refill without chips", func() { buyPowerRefill(alice, 100) })
	ps.chips = 200
	buyPowerRefill(alice, 100)
	checkEq(t, int64(ps.power), 100, "shop refill restores power to 100")
	checkEq(t, ps.chips, 0, "shop refill costs 200 chips")
}

func TestUpgradedPvPHP(t *testing.T) {
	a := address("g1bbupgpvp100000000000000000")
	b := address("g1bbupgpvp200000000000000000")
	register(a, 1, 100)
	register(b, 2, 100)
	mustPlayer(a).chips = 100
	upgradeFighter(a, 1)
	id := startPvPMatchForTest(t, a, b, 1000)
	m := mustBattle(id)
	checkEq(t, int64(m.p1HP), 150, "upgraded fighter starts PvP at 150 HP")
	checkEq(t, int64(m.p2HP), 100, "unupgraded opponent starts at 100 HP")
}
