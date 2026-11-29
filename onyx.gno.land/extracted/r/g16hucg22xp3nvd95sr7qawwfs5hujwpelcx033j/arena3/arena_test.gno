package arena3

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Unit tests cover the pure logic and the state flow. The live send
// and banker payout are not covered here: a unit test cannot be a tx
// origin, so those run in filetests/z0_arena_filetest.gno instead.
// Tests in one package share realm state, so every test uses its own
// addresses and never hardcodes instance ids.

func pay(amt int64) chain.Coins {
	return chain.Coins{{"ugnot", amt}}
}

func wrongDenom(amt int64) chain.Coins {
	return chain.Coins{{"gnot", amt}}
}

// setupPlayer registers a user and sets a deck of their 5 starters.
func setupPlayer(name string) (address, [5]int) {
	user := testutils.TestAddress(name)
	register(user)
	cards := GetCards(user)
	var deck [5]int
	for i, c := range cards {
		deck[i] = c.InstanceID
	}
	setDeck(user, deck)
	return user, deck
}

func TestRegisterStarters(cur realm, t *testing.T) {
	alice := testutils.TestAddress("reg-alice")
	register(alice)
	p := GetPlayer(alice)
	uassert.Equal(t, 1, p.Level, "new player is level 1")
	uassert.Equal(t, int64(0), p.XP, "new player has 0 XP")
	uassert.Equal(t, 0, p.Wins, "new player has 0 wins")
	cards := GetCards(alice)
	uassert.Equal(t, 5, len(cards), "register grants 5 starter cards")
	seen := map[int]bool{}
	for _, c := range cards {
		seen[c.CharID] = true
		uassert.Equal(t, 1, c.Level, "starter is level 1")
		uassert.Equal(t, false, c.Skill, "starter skill locked")
	}
	for id := 1; id <= 5; id++ {
		uassert.Equal(t, true, seen[id], "starter set is characters 1 to 5")
	}
	// Starter stats match the contract table.
	for _, c := range cards {
		if c.CharID == 1 {
			uassert.Equal(t, 80, c.HP, "Akira HP is 80")
			uassert.Equal(t, 14, c.ATK, "Akira ATK is 14")
		}
		if c.CharID == 10 {
			uassert.Equal(t, false, true, "starter set has no legendary")
		}
	}
}

func TestRegisterTwice(cur realm, t *testing.T) {
	alice := testutils.TestAddress("reg-twice")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "already registered", func() {
		register(alice)
	})
}

func TestSetDeckValid(cur realm, t *testing.T) {
	user, deck := setupPlayer("deck-ok")
	p := GetPlayer(user)
	uassert.Equal(t, true, p.DeckSet, "deck is set")
	out := Render("deck/" + user.String())
	uassert.True(t, strings.HasPrefix(out, "DECK "), "deck render starts with DECK")
	for _, id := range deck {
		uassert.True(t, strings.Contains(out, " "+strconv.Itoa(id)), "deck render lists each card")
	}
}

func TestSetDeckDuplicate(cur realm, t *testing.T) {
	alice := testutils.TestAddress("deck-dup")
	register(alice)
	cards := GetCards(alice)
	var deck [5]int
	for i := range deck {
		deck[i] = cards[0].InstanceID
	}
	uassert.PanicsWithMessage(t, cur, "duplicate card in deck", func() {
		setDeck(alice, deck)
	})
}

func TestSetDeckUnowned(cur realm, t *testing.T) {
	alice := testutils.TestAddress("deck-unowned-a")
	bob := testutils.TestAddress("deck-unowned-b")
	register(alice)
	register(bob)
	bobCards := GetCards(bob)
	aliceCards := GetCards(alice)
	deck := [5]int{
		bobCards[0].InstanceID,
		aliceCards[0].InstanceID, aliceCards[1].InstanceID,
		aliceCards[2].InstanceID, aliceCards[3].InstanceID,
	}
	uassert.PanicsWithMessage(t, cur, "card not owned by caller", func() {
		setDeck(alice, deck)
	})
}

func TestSetDeckUnknown(cur realm, t *testing.T) {
	alice := testutils.TestAddress("deck-unknown")
	register(alice)
	cards := GetCards(alice)
	deck := [5]int{999999, cards[0].InstanceID, cards[1].InstanceID, cards[2].InstanceID, cards[3].InstanceID}
	uassert.PanicsWithMessage(t, cur, "unknown card instance", func() {
		setDeck(alice, deck)
	})
}

func TestSetDeckNotRegistered(cur realm, t *testing.T) {
	ghost := testutils.TestAddress("deck-ghost")
	uassert.PanicsWithMessage(t, cur, "not registered", func() {
		setDeck(ghost, [5]int{0, 1, 2, 3, 4})
	})
}

func TestStartBattleNoDeck(cur realm, t *testing.T) {
	alice := testutils.TestAddress("battle-nodeck")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "deck not set", func() {
		startBattle(alice, 2, 1000)
	})
}

func TestStartBattleBadDifficulty(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-baddiff")
	uassert.PanicsWithMessage(t, cur, "invalid difficulty", func() {
		startBattle(user, 0, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "invalid difficulty", func() {
		startBattle(user, 4, 1000)
	})
}

func TestStartBattleTwice(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-twice")
	startBattle(user, 2, 1000)
	uassert.PanicsWithMessage(t, cur, "battle already active", func() {
		startBattle(user, 1, 1001)
	})
}

func TestBattleActionNoBattle(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-nobattle")
	uassert.PanicsWithMessage(t, cur, "no battle", func() {
		battleAction(user, 1, 1000)
	})
}

func TestBattleActionNotPlayerTurn(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-notturn")
	startBattle(user, 2, 1000)
	b := mustBattle(user)
	b.turn = "ai"
	uassert.PanicsWithMessage(t, cur, "not player turn", func() {
		battleAction(user, 1, 1001)
	})
}

func TestBattleActionInvalid(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-badaction")
	startBattle(user, 2, 1000)
	uassert.PanicsWithMessage(t, cur, "invalid action", func() {
		battleAction(user, 0, 1001)
	})
	uassert.PanicsWithMessage(t, cur, "invalid action", func() {
		battleAction(user, 5, 1001)
	})
}

func TestCalcDamage(cur realm, t *testing.T) {
	dmg, shield := calcDamage(14, 4, 10, false, 0)
	uassert.Equal(t, 10, dmg, "14 ATK vs 4 DEF is 10 damage")
	uassert.Equal(t, 0, shield, "no shield left")
	dmg, _ = calcDamage(14, 4, 15, false, 0)
	uassert.Equal(t, 15, dmg, "1.5x skill multiplier applies")
	dmg, _ = calcDamage(14, 4, 10, true, 0)
	uassert.Equal(t, 5, dmg, "defend halves damage")
	dmg, shield = calcDamage(14, 4, 10, false, 15)
	uassert.Equal(t, 0, dmg, "shield blocks all 10 damage")
	uassert.Equal(t, 5, shield, "shield keeps 5 after blocking 10")
	dmg, shield = calcDamage(14, 4, 20, false, 15)
	uassert.Equal(t, 5, dmg, "shield blocks 15 of 20 damage")
	uassert.Equal(t, 0, shield, "shield is spent")
	dmg, _ = calcDamage(3, 10, 10, false, 0)
	uassert.Equal(t, 1, dmg, "damage is at least 1")
	dmg, _ = calcDamage(3, 10, 10, true, 0)
	uassert.Equal(t, 1, dmg, "halved damage is still at least 1")
}

func TestBattleWinForced(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-win")
	startBattle(user, 1, 1000)
	b := mustBattle(user)
	// Last enemy card, 1 HP left: one attack wins.
	b.enemyIdx = 4
	b.enemyHP = 1
	battleAction(user, 1, 1001)
	uassert.Equal(t, "won", b.status, "battle is won")
	uassert.Equal(t, 1, GetPlayer(user).Wins, "win is counted")
	uassert.Equal(t, int64(20), GetPlayer(user).XP, "easy win pays 20 XP")
	uassert.Equal(t, true, b.xpAwarded, "XP is awarded")
	// A finished battle takes no more actions: no duplicate XP.
	uassert.PanicsWithMessage(t, cur, "battle not active", func() {
		battleAction(user, 1, 1002)
	})
	uassert.Equal(t, int64(20), GetPlayer(user).XP, "no XP on a second action")
	uassert.Equal(t, 1, GetPlayer(user).Wins, "no second win counted")
}

func TestBattleLossForced(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-loss")
	startBattle(user, 3, 1000)
	b := mustBattle(user)
	// Last player card, 1 HP left, enemy is a damage character so
	// every AI answer that is not a defend kills it.
	b.playerIdx = 4
	b.playerHP = 1
	b.enemyTeam[b.enemyIdx] = 9
	lost := false
	for h := int64(1001); h < 1100; h++ {
		if b.status != "active" {
			break
		}
		battleAction(user, 4, h)
		if b.status == "lost" {
			lost = true
		}
	}
	uassert.Equal(t, true, lost, "battle is eventually lost")
	uassert.Equal(t, 1, GetPlayer(user).Losses, "loss is counted")
	uassert.Equal(t, int64(0), GetPlayer(user).XP, "loss from 0 XP floors at 0")
	uassert.Equal(t, 1, GetPlayer(user).Level, "level never drops on a loss")
	uassert.Equal(t, true, b.xpAwarded, "XP is awarded once")
}

func TestBattleFullNatural(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-natural")
	startBattle(user, 2, 2000)
	b := mustBattle(user)
	turns := 0
	for b.status == "active" && turns < 300 {
		battleAction(user, 1, 2000+int64(turns))
		turns++
	}
	uassert.True(t, b.status == "won" || b.status == "lost", "a full attack-only battle ends")
	uassert.Equal(t, turns, b.turnCount, "one turn counter step per action")
	p := GetPlayer(user)
	uassert.Equal(t, 1, p.Wins+p.Losses, "exactly one result is recorded")
	if b.status == "won" {
		uassert.Equal(t, int64(40), p.XP, "normal win pays 40 XP once")
	} else {
		uassert.Equal(t, int64(0), p.XP, "loss from 0 XP floors at 0")
	}
}

func TestBattleSkillWithoutUnlock(cur realm, t *testing.T) {
	user, _ := setupPlayer("battle-skill-locked")
	startBattle(user, 2, 1000)
	uassert.PanicsWithMessage(t, cur, "skill not unlocked", func() {
		battleAction(user, 3, 1001)
	})
}

func TestBattleSkillWithoutEnergy(cur realm, t *testing.T) {
	user, deck := setupPlayer("battle-skill-energy")
	unlockSkill(user, deck[0], pay(skillPrice))
	startBattle(user, 2, 1000)
	b := mustBattle(user)
	b.playerEnergy = 0
	uassert.PanicsWithMessage(t, cur, "not enough energy", func() {
		battleAction(user, 3, 1001)
	})
}

func TestBattleSkillUse(cur realm, t *testing.T) {
	user := testutils.TestAddress("battle-skill-use")
	register(user)
	cards := GetCards(user)
	// Put a damage-skill card (Akira, char 1) first so it is active.
	var deck [5]int
	rest := 1
	for _, c := range cards {
		if c.CharID == 1 {
			deck[0] = c.InstanceID
		} else {
			deck[rest] = c.InstanceID
			rest++
		}
	}
	setDeck(user, deck)
	unlockSkill(user, deck[0], pay(skillPrice))
	startBattle(user, 2, 1000)
	b := mustBattle(user)
	energyBefore := b.playerEnergy
	enemyHPBefore := b.enemyHP
	battleAction(user, 3, 1001)
	uassert.Equal(t, energyBefore-1, b.playerEnergy, "skill costs 1 energy")
	uassert.True(t, b.enemyHP < enemyHPBefore || b.status != "active", "skill damages the enemy")
	uassert.Equal(t, "player", b.turn, "turn returns to the player")
}

func TestBuyCard(cur realm, t *testing.T) {
	alice := testutils.TestAddress("buy-ok")
	register(alice)
	id := buyCard(alice, 10, pay(50_000_000))
	inst := mustInstance(id)
	uassert.Equal(t, 10, inst.charID, "bought the legendary")
	uassert.Equal(t, alice, inst.owner, "buyer owns the card")
	uassert.Equal(t, 1, inst.level, "bought card is level 1")
	id2 := buyCard(alice, 4, pay(5_000_000))
	uassert.Equal(t, 4, mustInstance(id2).charID, "bought the rare")
}

func TestBuyCardNotForSale(cur realm, t *testing.T) {
	alice := testutils.TestAddress("buy-nosale")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "character not for sale", func() {
		buyCard(alice, 1, pay(5_000_000))
	})
	uassert.PanicsWithMessage(t, cur, "character not for sale", func() {
		buyCard(alice, 11, pay(5_000_000))
	})
}

func TestBuyCardWrongAmount(cur realm, t *testing.T) {
	alice := testutils.TestAddress("buy-wrongamt")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 5000000 ugnot", func() {
		buyCard(alice, 4, pay(4_999_999))
	})
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 5000000 ugnot", func() {
		buyCard(alice, 4, pay(0))
	})
	uassert.Equal(t, 5, len(GetCards(alice)), "failed buy mints nothing")
}

func TestBuyCardWrongDenom(cur realm, t *testing.T) {
	alice := testutils.TestAddress("buy-wrongdenom")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 5000000 ugnot", func() {
		buyCard(alice, 4, wrongDenom(5_000_000))
	})
	extra := chain.Coins{{"ugnot", 5_000_000}, {"gnot", 1}}
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 5000000 ugnot", func() {
		buyCard(alice, 4, extra)
	})
}

func TestUpgradeToCap(cur realm, t *testing.T) {
	alice := testutils.TestAddress("up-cap")
	register(alice)
	id := buyCard(alice, 4, pay(5_000_000))
	for lvl := 1; lvl < 10; lvl++ {
		upgradeCard(alice, id, pay(int64(lvl)*1_000_000))
	}
	inst := mustInstance(id)
	uassert.Equal(t, 10, inst.level, "card reaches level 10")
	hp, atk, def, _ := instStats(inst)
	uassert.Equal(t, 120, hp, "level 10 HP is base 75 plus 45")
	uassert.Equal(t, 34, atk, "level 10 ATK is base 16 plus 18")
	uassert.Equal(t, 14, def, "level 10 DEF is base 5 plus 9")
	uassert.True(t, hp <= 75+50 && atk <= 16+20 && def <= 5+10, "stats stay within the caps")
	uassert.PanicsWithMessage(t, cur, "card already at max level", func() {
		upgradeCard(alice, id, pay(10_000_000))
	})
}

func TestUpgradeWrongAmount(cur realm, t *testing.T) {
	alice := testutils.TestAddress("up-wrongamt")
	register(alice)
	id := buyCard(alice, 4, pay(5_000_000))
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 1000000 ugnot", func() {
		upgradeCard(alice, id, pay(999_999))
	})
	uassert.Equal(t, 1, mustInstance(id).level, "failed upgrade changes nothing")
}

func TestUpgradeUnowned(cur realm, t *testing.T) {
	alice := testutils.TestAddress("up-unowned-a")
	bob := testutils.TestAddress("up-unowned-b")
	register(alice)
	register(bob)
	id := buyCard(alice, 4, pay(5_000_000))
	uassert.PanicsWithMessage(t, cur, "card not owned by caller", func() {
		upgradeCard(bob, id, pay(1_000_000))
	})
}

func TestUnlockSkill(cur realm, t *testing.T) {
	alice := testutils.TestAddress("skill-ok")
	register(alice)
	id := buyCard(alice, 4, pay(5_000_000))
	unlockSkill(alice, id, pay(skillPrice))
	uassert.Equal(t, true, mustInstance(id).skill, "skill is unlocked")
	uassert.PanicsWithMessage(t, cur, "skill already unlocked", func() {
		unlockSkill(alice, id, pay(skillPrice))
	})
}

func TestUnlockSkillWrongAmount(cur realm, t *testing.T) {
	alice := testutils.TestAddress("skill-wrongamt")
	register(alice)
	id := buyCard(alice, 4, pay(5_000_000))
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 3000000 ugnot", func() {
		unlockSkill(alice, id, pay(2_999_999))
	})
	uassert.Equal(t, false, mustInstance(id).skill, "failed unlock changes nothing")
}

func TestLockUnlock(cur realm, t *testing.T) {
	alice := testutils.TestAddress("lock-ok")
	register(alice)
	lockGNOT(alice, 1_000_000, pay(1_000_000), 1000)
	p := GetPlayer(alice)
	uassert.Equal(t, int64(1_000_000), p.Locked, "lock records the amount")
	uassert.Equal(t, int64(1700), p.UnlockHeight, "unlock height is start plus 700")
	uassert.PanicsWithMessage(t, cur, "lock not yet unlocked", func() {
		unlockGNOT(alice, 1699)
	})
	amt := unlockGNOT(alice, 1700)
	uassert.Equal(t, int64(1_000_000), amt, "unlock returns the exact locked amount")
	uassert.Equal(t, int64(0), GetPlayer(alice).Locked, "lock is zeroed")
	uassert.PanicsWithMessage(t, cur, "no active lock", func() {
		unlockGNOT(alice, 1800)
	})
}

func TestLockWrongAmount(cur realm, t *testing.T) {
	alice := testutils.TestAddress("lock-wrongamt")
	register(alice)
	uassert.PanicsWithMessage(t, cur, "payment must be exactly 2000000 ugnot", func() {
		lockGNOT(alice, 2_000_000, pay(1_999_999), 1000)
	})
	uassert.PanicsWithMessage(t, cur, "lock amount must be positive", func() {
		lockGNOT(alice, 0, pay(0), 1000)
	})
	uassert.Equal(t, int64(0), GetPlayer(alice).Locked, "failed lock changes nothing")
}

func TestLockTwice(cur realm, t *testing.T) {
	alice := testutils.TestAddress("lock-twice")
	register(alice)
	lockGNOT(alice, 1_000_000, pay(1_000_000), 1000)
	uassert.PanicsWithMessage(t, cur, "lock already active", func() {
		lockGNOT(alice, 1_000_000, pay(1_000_000), 1001)
	})
}

func TestUnlockByNonOwner(cur realm, t *testing.T) {
	alice := testutils.TestAddress("lock-nonowner-a")
	bob := testutils.TestAddress("lock-nonowner-b")
	register(alice)
	register(bob)
	lockGNOT(alice, 1_000_000, pay(1_000_000), 1000)
	uassert.PanicsWithMessage(t, cur, "no active lock", func() {
		unlockGNOT(bob, 2000)
	})
	uassert.Equal(t, int64(1_000_000), GetPlayer(alice).Locked, "a stranger cannot touch the lock")
	uassert.Equal(t, int64(1_000_000), unlockGNOT(alice, 2000), "only the owner withdraws")
}

func TestAwardXPLevelUp(cur realm, t *testing.T) {
	alice := testutils.TestAddress("xp-level")
	register(alice)
	ps := mustPlayer(alice)
	ps.xp = 95
	awardXP(ps, 20)
	uassert.Equal(t, 2, ps.level, "100 XP levels up")
	uassert.Equal(t, int64(15), ps.xp, "leftover XP carries over")
	awardXP(ps, 200)
	uassert.Equal(t, 3, ps.level, "200 XP at level 2 levels up once")
	uassert.Equal(t, int64(15), ps.xp, "leftover after the second level up")
}

func TestAwardXPLockBonus(cur realm, t *testing.T) {
	alice := testutils.TestAddress("xp-lock")
	register(alice)
	lockGNOT(alice, 1_000_000, pay(1_000_000), 1000)
	ps := mustPlayer(alice)
	awardXP(ps, 40)
	uassert.Equal(t, int64(50), ps.xp, "locked XP is plus 25 percent")
}

func TestEnemyScaling(cur realm, t *testing.T) {
	hp, atk, def, _ := enemyStats(1, 1)
	uassert.Equal(t, 64, hp, "easy HP is 0.8x of 80")
	uassert.Equal(t, 11, atk, "easy ATK is 0.8x of 14")
	hp, atk, def, _ = enemyStats(1, 2)
	uassert.Equal(t, 80, hp, "normal HP is 1.0x")
	uassert.Equal(t, 14, atk, "normal ATK is 1.0x")
	hp, atk, def, _ = enemyStats(1, 3)
	uassert.Equal(t, 104, hp, "hard HP is 1.3x of 80")
	uassert.Equal(t, 18, atk, "hard ATK is 1.3x of 14")
	uassert.True(t, def >= 0, "DEF never goes negative")
}

func TestEnemyTeamDeterministic(cur realm, t *testing.T) {
	alice := testutils.TestAddress("enemy-team")
	a := enemyTeamFor(alice, 5000)
	b := enemyTeamFor(alice, 5000)
	for i := 0; i < 5; i++ {
		uassert.Equal(t, a[i], b[i], "same user and height, same team")
		uassert.True(t, a[i] >= 1 && a[i] <= 10, "enemy character id is 1 to 10")
	}
}

func TestRender(cur realm, t *testing.T) {
	user, _ := setupPlayer("render-user")
	out := Render(user.String())
	uassert.True(t, strings.Contains(out, "PLAYER "+user.String()), "player render names the player")
	uassert.True(t, strings.Contains(out, "LEVEL 1\n"), "player render shows level 1")
	uassert.True(t, strings.Contains(out, "LOCKED 0\n"), "player render shows no lock")

	cards := Render("cards/" + user.String())
	uassert.Equal(t, 5, strings.Count(cards, "CARD "), "cards render lists 5 instances")
	uassert.True(t, strings.Contains(cards, "CARD "), "cards render uses the CARD format")

	shop := Render("shop")
	uassert.True(t, strings.Contains(shop, "SHOP 10 50000000 Legendary\n"), "shop lists the legendary at 50 GNOT")
	uassert.True(t, strings.Contains(shop, "SHOP 4 5000000 Rare\n"), "shop lists a rare at 5 GNOT")
	uassert.Equal(t, false, strings.Contains(shop, "SHOP 1 "), "commons are not sold")

	lock := Render("lock/" + user.String())
	uassert.Equal(t, "LOCK 0 0 0 0\n", lock, "empty lock render")

	none := Render("battle/" + user.String())
	uassert.Equal(t, "BATTLE none\n", none, "no battle renders as none")

	startBattle(user, 2, 1000)
	battle := Render("battle/" + user.String())
	uassert.True(t, strings.HasPrefix(battle, "BATTLE active "), "battle render shows an active battle")

	// Force a win, then the leaderboard must list the winner.
	b := mustBattle(user)
	b.enemyIdx = 4
	b.enemyHP = 1
	battleAction(user, 1, 1001)
	board := Render("leaderboard")
	uassert.True(t, strings.Contains(board, "LEADER "+user.String()+" 1 1 40\n"), "leaderboard lists the winner")
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	// Winner first: force a win for carol, a loss for dave.
	carol, _ := setupPlayer("board-carol")
	dave, _ := setupPlayer("board-dave")
	startBattle(carol, 1, 1000)
	b := mustBattle(carol)
	b.enemyIdx = 4
	b.enemyHP = 1
	battleAction(carol, 1, 1001)
	startBattle(dave, 3, 1000)
	bd := mustBattle(dave)
	bd.playerIdx = 4
	bd.playerHP = 1
	bd.enemyTeam[bd.enemyIdx] = 9
	for h := int64(1001); h < 1100 && bd.status == "active"; h++ {
		battleAction(dave, 4, h)
	}
	board := Leaderboard()
	uassert.True(t, len(board) >= 2, "leaderboard has both players")
	first := -1
	second := -1
	for i, p := range board {
		if p.User == carol {
			first = i
		}
		if p.User == dave {
			second = i
		}
	}
	uassert.True(t, first >= 0 && second >= 0 && first < second, "winner ranks above loser")
}

// forceLoss plays end-turn until the battle is lost. The enemy is a
// damage character so every AI answer that is not a defend kills the
// player's last 1 HP card.
func forceLoss(user address, startHeight int64) bool {
	b := mustBattle(user)
	b.playerIdx = 4
	b.playerHP = 1
	b.enemyTeam[b.enemyIdx] = 9
	for h := startHeight; h < startHeight+100; h++ {
		if b.status != "active" {
			break
		}
		battleAction(user, 4, h)
	}
	return b.status == "lost"
}

func TestLoseXPFromBalance(cur realm, t *testing.T) {
	user, _ := setupPlayer("lose-xp")
	mustPlayer(user).xp = 25
	startBattle(user, 3, 1000)
	lost := forceLoss(user, 1001)
	uassert.Equal(t, true, lost, "battle is eventually lost")
	uassert.Equal(t, 1, GetPlayer(user).Losses, "loss is counted once")
	uassert.Equal(t, int64(15), GetPlayer(user).XP, "loss costs 10 XP from the balance")
	uassert.Equal(t, 1, GetPlayer(user).Level, "level never drops on a loss")
}

func TestLoseXPFloor(cur realm, t *testing.T) {
	user, _ := setupPlayer("lose-xp-floor")
	mustPlayer(user).xp = 5
	startBattle(user, 3, 1000)
	lost := forceLoss(user, 1001)
	uassert.Equal(t, true, lost, "battle is eventually lost")
	uassert.Equal(t, int64(0), GetPlayer(user).XP, "loss from 5 XP floors at 0")
	uassert.Equal(t, 1, GetPlayer(user).Level, "level stays 1 at the floor")
}

func TestPvPChallengeGuards(cur realm, t *testing.T) {
	alice, _ := setupPlayer("pvp-guard-a")
	bob, _ := setupPlayer("pvp-guard-b")
	ghost := testutils.TestAddress("pvp-guard-ghost")
	uassert.PanicsWithMessage(t, cur, "cannot challenge yourself", func() {
		createChallenge(alice, alice)
	})
	uassert.PanicsWithMessage(t, cur, "not registered", func() {
		createChallenge(alice, ghost)
	})
	uassert.PanicsWithMessage(t, cur, "not registered", func() {
		createChallenge(ghost, bob)
	})
	carol := testutils.TestAddress("pvp-guard-nodeck")
	register(carol)
	uassert.PanicsWithMessage(t, cur, "opponent deck not set", func() {
		createChallenge(alice, carol)
	})
	dave := testutils.TestAddress("pvp-guard-dnodeck")
	register(dave)
	uassert.PanicsWithMessage(t, cur, "deck not set", func() {
		createChallenge(dave, bob)
	})
	id := createChallenge(alice, bob)
	uassert.PanicsWithMessage(t, cur, "challenge already pending", func() {
		createChallenge(alice, bob)
	})
	uassert.PanicsWithMessage(t, cur, "challenge already pending", func() {
		createChallenge(bob, alice)
	})
	uassert.PanicsWithMessage(t, cur, "unknown challenge", func() {
		acceptChallenge(bob, 999999)
	})
	uassert.PanicsWithMessage(t, cur, "only the challenger can cancel", func() {
		cancelChallenge(bob, id)
	})
	uassert.PanicsWithMessage(t, cur, "only the challenged player can decline", func() {
		declineChallenge(alice, id)
	})
	declineChallenge(bob, id)
	uassert.Equal(t, "declined", GetPvPChallenge(id).Status, "declined challenge records it")
	uassert.PanicsWithMessage(t, cur, "challenge not pending", func() {
		acceptChallenge(bob, id)
	})
	id2 := createChallenge(alice, bob)
	cancelChallenge(alice, id2)
	uassert.Equal(t, "cancelled", GetPvPChallenge(id2).Status, "cancelled challenge records it")
	// A fresh challenge can be opened after the old one closed.
	createChallenge(alice, bob)
}

func TestPvPTurnsAlternate(cur realm, t *testing.T) {
	alice, _ := setupPlayer("pvp-turns-a")
	bob, _ := setupPlayer("pvp-turns-b")
	carol, _ := setupPlayer("pvp-turns-c")
	id := createChallenge(alice, bob)
	acceptChallenge(bob, id)
	uassert.PanicsWithMessage(t, cur, "not your turn", func() {
		pvpBattleAction(bob, id, 1)
	})
	uassert.PanicsWithMessage(t, cur, "not your turn", func() {
		pvpBattleAction(carol, id, 1)
	})
	uassert.PanicsWithMessage(t, cur, "invalid action", func() {
		pvpBattleAction(alice, id, 0)
	})
	pvpBattleAction(alice, id, 4)
	pb := mustPvPBattle(id)
	uassert.Equal(t, bob, pb.turn, "turn passes to the opponent")
	uassert.Equal(t, 1, pb.turnCount, "one turn counter step per action")
	pvpBattleAction(bob, id, 4)
	uassert.Equal(t, alice, pb.turn, "turn passes back to the challenger")
	uassert.Equal(t, 2, pb.turnCount, "turn counter steps once per action")
}

func TestPvPFullFlow(cur realm, t *testing.T) {
	alice, _ := setupPlayer("pvp-flow-a")
	bob, _ := setupPlayer("pvp-flow-b")
	mustPlayer(bob).xp = 25
	id := createChallenge(alice, bob)
	ch := GetPvPChallenge(id)
	uassert.Equal(t, "pending", ch.Status, "challenge starts pending")
	uassert.PanicsWithMessage(t, cur, "only the challenged player can accept", func() {
		acceptChallenge(alice, id)
	})
	acceptChallenge(bob, id)
	pb := mustPvPBattle(id)
	uassert.Equal(t, "active", pb.status, "battle is active after accept")
	uassert.Equal(t, alice, pb.turn, "challenger moves first")
	// Force a fast win: bob's last card, 1 HP left.
	pb.b.idx = 4
	pb.b.hp = 1
	pvpBattleAction(alice, id, 1)
	uassert.Equal(t, "finished", pb.status, "battle ends when the team is spent")
	uassert.Equal(t, alice, pb.winner, "challenger wins")
	uassert.Equal(t, 1, GetPlayer(alice).Wins, "win is counted once")
	uassert.Equal(t, int64(40), GetPlayer(alice).XP, "pvp win pays 40 XP")
	uassert.Equal(t, 1, GetPlayer(bob).Losses, "loss is counted once")
	uassert.Equal(t, int64(15), GetPlayer(bob).XP, "pvp loss costs 10 XP")
	uassert.Equal(t, 1, GetPlayer(bob).Level, "loser level never drops")
	uassert.Equal(t, true, pb.xpAwarded, "XP is awarded once")
	uassert.PanicsWithMessage(t, cur, "pvp battle not active", func() {
		pvpBattleAction(alice, id, 1)
	})
	uassert.Equal(t, int64(40), GetPlayer(alice).XP, "no XP on a second action")
	uassert.Equal(t, 1, GetPlayer(alice).Wins, "no second win counted")
}

func TestPvPSkillWithoutUnlock(cur realm, t *testing.T) {
	alice, _ := setupPlayer("pvp-skill-a")
	bob, _ := setupPlayer("pvp-skill-b")
	id := createChallenge(alice, bob)
	acceptChallenge(bob, id)
	uassert.PanicsWithMessage(t, cur, "skill not unlocked", func() {
		pvpBattleAction(alice, id, 3)
	})
}

func TestPvPRender(cur realm, t *testing.T) {
	alice, _ := setupPlayer("pvp-render-a")
	bob, _ := setupPlayer("pvp-render-b")
	id := createChallenge(alice, bob)
	out := Render("pvp/" + alice.String())
	uassert.True(t, strings.Contains(out, "PVPCH "+strconv.Itoa(id)+" "+alice.String()+" "+bob.String()+" pending\n"), "pvp render lists the pending challenge")
	outB := Render("pvp/" + bob.String())
	uassert.True(t, strings.Contains(outB, "PVPCH "), "opponent sees the challenge too")
	none := Render("pvp/" + testutils.TestAddress("pvp-render-none").String())
	uassert.Equal(t, "PVPCH none\n", none, "no challenges renders as none")
	battleNone := Render("pvpbattle/" + strconv.Itoa(id))
	uassert.Equal(t, "PVPBATTLE none\n", battleNone, "no battle yet renders as none")
	acceptChallenge(bob, id)
	battle := Render("pvpbattle/" + strconv.Itoa(id))
	uassert.True(t, strings.HasPrefix(battle, "PVPBATTLE "+strconv.Itoa(id)+" active "), "pvp battle render shows an active battle")
	list := ListPvPChallenges(bob)
	uassert.Equal(t, 1, len(list), "opponent lists one challenge")
	uassert.Equal(t, "accepted", list[0].Status, "accepted challenge shows accepted")
}

func TestQueueJoinLeave(cur realm, t *testing.T) {
	alice, _ := setupPlayer("queue-join-a")
	uassert.Equal(t, "QUEUE empty\n", Render("queue"), "queue starts empty")
	id := joinQueue(alice)
	uassert.Equal(t, -1, id, "first joiner waits")
	uassert.Equal(t, 1, queuePosition(alice), "joiner is first in line")
	uassert.Equal(t, "QUEUE "+alice.String()+"\n", Render("queue"), "queue render lists the waiter")
	uassert.True(t, strings.Contains(Render("pvp/"+alice.String()), "QUEUEWAITING "+alice.String()+" 1\n"), "pvp render shows the waiter")
	leaveQueue(alice)
	uassert.Equal(t, 0, queuePosition(alice), "leaver is out of line")
	uassert.Equal(t, "QUEUE empty\n", Render("queue"), "queue is empty after leaving")
	uassert.PanicsWithMessage(t, cur, "not in queue", func() {
		leaveQueue(alice)
	})
}

func TestQueueGuards(cur realm, t *testing.T) {
	ghost := testutils.TestAddress("queue-guard-ghost")
	uassert.PanicsWithMessage(t, cur, "not registered", func() {
		joinQueue(ghost)
	})
	nodeck := testutils.TestAddress("queue-guard-nodeck")
	register(nodeck)
	uassert.PanicsWithMessage(t, cur, "deck not set", func() {
		joinQueue(nodeck)
	})
	carol, _ := setupPlayer("queue-guard-c")
	joinQueue(carol)
	uassert.PanicsWithMessage(t, cur, "already in queue", func() {
		joinQueue(carol)
	})
	// Carol is matched by Dave, then she cannot queue again while the
	// battle is still running.
	dave, _ := setupPlayer("queue-guard-d")
	joinQueue(dave)
	uassert.PanicsWithMessage(t, cur, "already in a pvp battle", func() {
		joinQueue(carol)
	})
}

func TestQueueMatchStartsBattle(cur realm, t *testing.T) {
	alice, _ := setupPlayer("queue-match-a")
	bob, _ := setupPlayer("queue-match-b")
	carol, _ := setupPlayer("queue-match-c")
	dave, _ := setupPlayer("queue-match-d")
	// The line holds at most one waiter: the second joiner matches at
	// once, so nobody ever waits behind anyone.
	uassert.Equal(t, -1, joinQueue(alice), "alice waits")
	id := joinQueue(bob)
	uassert.True(t, id >= 0, "bob starts a battle at once")
	pb := mustPvPBattle(id)
	uassert.Equal(t, "active", pb.status, "matched battle is active")
	uassert.Equal(t, alice, pb.challenger, "first in line is the challenger")
	uassert.Equal(t, bob, pb.opponent, "second joiner is the opponent")
	uassert.Equal(t, alice, pb.turn, "challenger moves first")
	uassert.Equal(t, 0, len(GetQueue()), "queue is empty after the match")
	// Carol waits, Dave matches her.
	uassert.Equal(t, -1, joinQueue(carol), "carol waits")
	id2 := joinQueue(dave)
	uassert.True(t, id2 >= 0 && id2 != id, "dave starts a second battle")
	uassert.Equal(t, 0, len(GetQueue()), "queue is empty after both matches")
	uassert.Equal(t, "accepted", GetPvPChallenge(id).Status, "matched battle keeps an accepted challenge record")
	uassert.Equal(t, "active", GetPvPBattle(id).Status, "matched battle reads back active")
}

func TestQueueFullFlowXP(cur realm, t *testing.T) {
	alice, _ := setupPlayer("queue-flow-a")
	bob, _ := setupPlayer("queue-flow-b")
	mustPlayer(bob).xp = 25
	joinQueue(alice)
	id := joinQueue(bob)
	pb := mustPvPBattle(id)
	uassert.Equal(t, "active", pb.status, "matched battle is active")
	// Turns alternate, same as a challenged battle.
	uassert.PanicsWithMessage(t, cur, "not your turn", func() {
		pvpBattleAction(bob, id, 1)
	})
	// Force a fast win: bob's last card, 1 HP left.
	pb.b.idx = 4
	pb.b.hp = 1
	pvpBattleAction(alice, id, 1)
	uassert.Equal(t, "finished", pb.status, "battle ends when the team is spent")
	uassert.Equal(t, alice, pb.winner, "challenger wins")
	uassert.Equal(t, 1, GetPlayer(alice).Wins, "win is counted once")
	uassert.Equal(t, int64(40), GetPlayer(alice).XP, "pvp win pays 40 XP")
	uassert.Equal(t, 1, GetPlayer(bob).Losses, "loss is counted once")
	uassert.Equal(t, int64(15), GetPlayer(bob).XP, "pvp loss costs 10 XP")
	uassert.Equal(t, 1, GetPlayer(bob).Level, "loser level never drops")
	uassert.PanicsWithMessage(t, cur, "pvp battle not active", func() {
		pvpBattleAction(alice, id, 1)
	})
	// After the battle ends, both can queue again.
	uassert.Equal(t, -1, joinQueue(alice), "winner can queue again")
	leaveQueue(alice)
}

func TestQueueRender(cur realm, t *testing.T) {
	alice, _ := setupPlayer("queue-render-a")
	bob, _ := setupPlayer("queue-render-b")
	joinQueue(alice)
	out := Render("pvp/" + alice.String())
	uassert.True(t, strings.Contains(out, "QUEUEWAITING "+alice.String()+" 1\n"), "waiter sees the queue line")
	joinQueue(bob)
	out = Render("pvp/" + alice.String())
	uassert.True(t, strings.Contains(out, "PVPCH "), "matched player sees the challenge line")
	uassert.True(t, !strings.Contains(out, "QUEUEWAITING"), "queue line is gone after the match")
	none := Render("pvp/" + testutils.TestAddress("queue-render-none").String())
	uassert.Equal(t, "PVPCH none\n", none, "stranger sees none")
}
