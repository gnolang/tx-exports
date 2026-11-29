package arena2

import (
	"chain/runtime"

	"gno.land/p/nt/ufmt/v0"
)

// Battle: one active battle per player, player turn first. Each
// BattleAction is one full turn: the player acts, then the AI answers
// in the same call, and the turn counter advances by exactly one. A
// second action is therefore always the next turn, never a duplicate
// of the same turn. Actions: 1 attack, 2 defend (halve the next
// incoming damage), 3 special skill (costs 1 energy, skill must be
// unlocked), 4 end turn.
//
// Damage = max(1, ATK - DEF) * multiplier. A defending target halves
// the damage (minimum 1). Petal Shield blocks the next 15 damage.
// Frost Arrow also gives the enemy -2 ATK on its next attack.
//
// The active card fights until its HP hits 0, then the next card in
// the team enters at full HP. The first side with no cards left loses.
// XP is awarded exactly once, when the battle ends: win easy +20,
// normal +40, hard +80; loss -10 XP (floor 0, level never drops).
// A locked player earns +25% XP on wins only; losses are flat -10.
// Level up costs level*100 XP, checked after every award.

const (
	diffEasy     = 1
	diffNormal   = 2
	diffHard     = 3
	loseXPAmount = 10 // XP lost on a battle loss, flat, floor 0
)

type battleState struct {
	user         address
	difficulty   int
	status       string // active, won, lost
	turn         string // player, ai
	turnCount    int
	playerTeam   [5]int // instance ids
	enemyTeam    [5]int // character ids
	playerIdx    int
	enemyIdx     int
	playerHP     int
	enemyHP      int
	playerEnergy int
	enemyEnergy  int
	playerDefend bool
	enemyDefend  bool
	playerShield int
	enemyShield  int
	playerDebuff int // -ATK on the player's next attack, from Frost Arrow
	enemyDebuff  int // -ATK on the enemy's next attack
	xpAwarded    bool
}

// BattleInfo is the read view of one battle.
type BattleInfo struct {
	User       address
	Difficulty int
	Status     string
	Turn       string
	TurnCount  int
	PlayerHP   int
	EnemyHP    int
	EnemyChar  int
}

// StartBattle starts a battle against an AI team at the given
// difficulty: 1 easy, 2 normal, 3 hard. Requires a registered player
// with a valid 5-card deck set, and no battle already active.
func StartBattle(cur realm, difficulty int) {
	runtime.AssertOriginCall()
	startBattle(cur.Previous().Address(), difficulty, runtime.ChainHeight())
}

func startBattle(user address, difficulty int, height int64) {
	ps := mustPlayer(user)
	if !ps.deckSet {
		panic("deck not set")
	}
	if difficulty < diffEasy || difficulty > diffHard {
		panic("invalid difficulty")
	}
	if v := battles.Get(user.String()); v != nil && v.(*battleState).status == "active" {
		panic("battle already active")
	}
	enemy := enemyTeamFor(user, height)
	b := &battleState{
		user:       user,
		difficulty: difficulty,
		status:     "active",
		turn:       "player",
		playerTeam: ps.deck,
		enemyTeam:  enemy,
	}
	b.playerHP, _, _, b.playerEnergy = activePlayerStats(b, ps)
	b.enemyHP, _, _, b.enemyEnergy = activeEnemyStats(b)
	battles.Set(user.String(), b)
}

// BattleAction plays one turn. Validates: a battle exists and is
// active, it is the player's turn, and for a skill the active card's
// skill is unlocked and the player has energy. Applies the player
// action, then the AI answer, updates HP, and ends the battle on a
// win or a loss, awarding XP exactly once.
func BattleAction(cur realm, action int) {
	runtime.AssertOriginCall()
	battleAction(cur.Previous().Address(), action, runtime.ChainHeight())
}

func battleAction(user address, action int, height int64) {
	ps := mustPlayer(user)
	b := mustBattle(user)
	if b.status != "active" {
		panic("battle not active")
	}
	if b.turn != "player" {
		panic("not player turn")
	}
	if action < 1 || action > 4 {
		panic("invalid action")
	}
	applyPlayerAction(b, ps, action)
	if b.status != "active" {
		return
	}
	b.turn = "ai"
	applyAIAction(b, ps, height)
	b.turn = "player"
	b.turnCount++
}

// applyPlayerAction resolves the player's action against the enemy.
func applyPlayerAction(b *battleState, ps *playerState, action int) {
	_, pAtk, _, _ := activePlayerStats(b, ps)
	_, _, eDef, _ := activeEnemyStats(b)
	switch action {
	case 1:
		dmg, shieldLeft := calcDamage(pAtk, eDef, 10, b.enemyDefend, b.enemyShield)
		b.enemyShield = shieldLeft
		b.enemyDefend = false
		b.enemyHP -= dmg
	case 2:
		b.playerDefend = true
	case 3:
		inst := mustInstance(b.playerTeam[b.playerIdx])
		if !inst.skill {
			panic("skill not unlocked")
		}
		if b.playerEnergy < skillCost {
			panic("not enough energy")
		}
		b.playerEnergy -= skillCost
		applySkill(b, ps, true)
	case 4:
		// End turn: no player action, the AI still answers.
	}
	if b.status == "active" && b.enemyHP <= 0 {
		// Attack and end-turn paths land here. The skill path already
		// advanced the enemy inside applySkill, and its status is
		// "won" by then, so this guard also prevents a double advance.
		advanceEnemy(b)
	}
}

// applySkill resolves a skill use by the side to move: isPlayer true
// means the player's active card, false the enemy's. Damage skills
// hit the other side; heals and shields help the user's own side.
func applySkill(b *battleState, ps *playerState, isPlayer bool) {
	var d charDef
	var atk, def int
	if isPlayer {
		inst := mustInstance(b.playerTeam[b.playerIdx])
		d = charDefByID(inst.charID)
		_, atk, _, _ = activePlayerStats(b, ps)
		_, _, def, _ = activeEnemyStats(b)
	} else {
		d = charDefByID(b.enemyTeam[b.enemyIdx])
		_, atk, _, _ = activeEnemyStats(b)
		_, _, def, _ = activePlayerStats(b, ps)
	}
	switch d.skillK {
	case skillHeal:
		if isPlayer {
			maxHP, _, _, _ := activePlayerStats(b, ps)
			b.playerHP += d.healAmt
			if b.playerHP > maxHP {
				b.playerHP = maxHP
			}
		} else {
			maxHP, _, _, _ := activeEnemyStats(b)
			b.enemyHP += d.healAmt
			if b.enemyHP > maxHP {
				b.enemyHP = maxHP
			}
		}
	case skillShield:
		if isPlayer {
			b.playerShield = d.shield
		} else {
			b.enemyShield = d.shield
		}
	case skillDebuff:
		dmg, shieldLeft := calcDamage(atk, def, d.mult10, targetDefending(b, !isPlayer), targetShield(b, !isPlayer))
		setTargetShield(b, !isPlayer, shieldLeft)
		setTargetDefending(b, !isPlayer, false)
		hitTarget(b, !isPlayer, dmg)
		if isPlayer {
			b.enemyDebuff = d.debuff
		} else {
			b.playerDebuff = d.debuff
		}
	case skillDamageHeal:
		dmg, shieldLeft := calcDamage(atk, def, d.mult10, targetDefending(b, !isPlayer), targetShield(b, !isPlayer))
		setTargetShield(b, !isPlayer, shieldLeft)
		setTargetDefending(b, !isPlayer, false)
		hitTarget(b, !isPlayer, dmg)
		if isPlayer {
			maxHP, _, _, _ := activePlayerStats(b, ps)
			b.playerHP += d.healAmt
			if b.playerHP > maxHP {
				b.playerHP = maxHP
			}
		} else {
			maxHP, _, _, _ := activeEnemyStats(b)
			b.enemyHP += d.healAmt
			if b.enemyHP > maxHP {
				b.enemyHP = maxHP
			}
		}
	default: // skillDamage
		dmg, shieldLeft := calcDamage(atk, def, d.mult10, targetDefending(b, !isPlayer), targetShield(b, !isPlayer))
		setTargetShield(b, !isPlayer, shieldLeft)
		setTargetDefending(b, !isPlayer, false)
		hitTarget(b, !isPlayer, dmg)
	}
	if isPlayer && b.enemyHP <= 0 {
		advanceEnemy(b)
	}
	if !isPlayer && b.playerHP <= 0 {
		advancePlayer(b, ps)
	}
}

// applyAIAction resolves the enemy's answer. Deterministic from
// height and turn count: under 30 it uses its skill if it has energy,
// 90 or over it defends, otherwise it attacks.
func applyAIAction(b *battleState, ps *playerState, height int64) {
	_, eAtk, _, _ := activeEnemyStats(b)
	_, _, pDef, _ := activePlayerStats(b, ps)
	eAtk -= b.enemyDebuff
	if eAtk < 1 {
		eAtk = 1
	}
	b.enemyDebuff = 0
	roll := aiRoll(height, b.turnCount)
	if b.enemyEnergy >= skillCost && roll < 30 {
		b.enemyEnergy -= skillCost
		applySkill(b, ps, false)
		return
	}
	if roll >= 90 {
		b.enemyDefend = true
		return
	}
	dmg, shieldLeft := calcDamage(eAtk, pDef, 10, b.playerDefend, b.playerShield)
	b.playerShield = shieldLeft
	b.playerDefend = false
	b.playerHP -= dmg
	if b.playerHP <= 0 {
		advancePlayer(b, ps)
	}
}

// advanceEnemy moves the enemy to its next card at full HP, or ends
// the battle as a win when the team is spent.
func advanceEnemy(b *battleState) {
	b.enemyIdx++
	b.enemyDebuff = 0
	b.enemyDefend = false
	b.enemyShield = 0
	if b.enemyIdx >= 5 {
		finishBattle(b, true)
		return
	}
	b.enemyHP, _, _, b.enemyEnergy = activeEnemyStats(b)
}

// advancePlayer moves the player to the next deck card at full HP, or
// ends the battle as a loss when the deck is spent.
func advancePlayer(b *battleState, ps *playerState) {
	b.playerIdx++
	b.playerDebuff = 0
	b.playerDefend = false
	b.playerShield = 0
	if b.playerIdx >= 5 {
		finishBattle(b, false)
		return
	}
	b.playerHP, _, _, b.playerEnergy = activePlayerStats(b, ps)
}

// finishBattle records the result and awards XP exactly once.
func finishBattle(b *battleState, won bool) {
	if won {
		b.status = "won"
	} else {
		b.status = "lost"
	}
	if b.xpAwarded {
		return
	}
	b.xpAwarded = true
	ps := mustPlayer(b.user)
	if won {
		ps.wins++
		awardXP(ps, xpForResult(b.difficulty))
	} else {
		ps.losses++
		loseXP(ps, loseXPAmount)
	}
}

// xpForResult returns base XP for a win: easy 20, normal 40, hard 80.
func xpForResult(difficulty int) int64 {
	switch difficulty {
	case diffEasy:
		return 20
	case diffHard:
		return 80
	default:
		return 40
	}
}

// loseXP takes XP on a battle loss, never below 0. The level never
// drops: losing only eats progress toward the next level.
func loseXP(ps *playerState, amt int64) {
	ps.xp -= amt
	if ps.xp < 0 {
		ps.xp = 0
	}
}

// awardXP adds XP, with +25% while the player has an active lock,
// and levels up at level*100 XP per level.
func awardXP(ps *playerState, amt int64) {
	if ps.locked > 0 {
		amt = amt * (100 + lockBonusXP) / 100
	}
	ps.xp += amt
	for ps.xp >= int64(ps.level*100) {
		ps.xp -= int64(ps.level * 100)
		ps.level++
	}
}

// calcDamage returns damage for ATK vs DEF with a x10 multiplier.
// Base damage is at least 1. A defending target halves the damage,
// minimum 1. A shield absorbs damage first and is reduced by what
// it blocked. Returns the damage dealt and the shield left.
func calcDamage(atk, def, mult10 int, defending bool, shield int) (int, int) {
	base := atk - def
	if base < 1 {
		base = 1
	}
	dmg := base * mult10 / 10
	if dmg < 1 {
		dmg = 1
	}
	if defending {
		dmg = dmg / 2
		if dmg < 1 {
			dmg = 1
		}
	}
	if shield > 0 {
		if shield >= dmg {
			return 0, shield - dmg
		}
		return dmg - shield, 0
	}
	return dmg, 0
}

// enemyTeamFor derives the 5-card enemy team from block height plus
// the caller address. Height is public, so the team is predictable.
// Demo only.
func enemyTeamFor(user address, height int64) [5]int {
	var team [5]int
	seed := height
	s := user.String()
	for i := 0; i < len(s); i++ {
		seed = seed*31 + int64(s[i])
	}
	for i := 0; i < 5; i++ {
		seed = lcg(seed)
		team[i] = 1 + int(seed%10)
	}
	return team
}

// enemyStats returns the scaled stats of an enemy character: easy
// 0.8x, normal 1.0x, hard 1.3x.
func enemyStats(charID, difficulty int) (hp, atk, def, energy int) {
	d := charDefByID(charID)
	mult := 10
	switch difficulty {
	case diffEasy:
		mult = 8
	case diffHard:
		mult = 13
	}
	hp = d.hp * mult / 10
	atk = d.atk * mult / 10
	def = d.def * mult / 10
	energy = d.energy
	if hp < 1 {
		hp = 1
	}
	if atk < 1 {
		atk = 1
	}
	return hp, atk, def, energy
}

// aiRoll derives the AI's deterministic choice roll, 0-99, from
// height and turn count. Height is public, so the choice is
// predictable. Demo only.
func aiRoll(height int64, turnCount int) int {
	seed := lcg(height + int64(turnCount)*7919)
	return int(seed % 100)
}

// lcg is the shared deterministic generator. It reads the high bits
// well enough for a demo pick; the low bits of an LCG are badly
// distributed, so callers that need a uniform pick use the value
// after this step, not the raw height.
func lcg(state int64) int64 {
	state = state % 2147483648
	if state < 0 {
		state = -state
	}
	return (state*1103515245 + 12345) % 2147483648
}

func activePlayerStats(b *battleState, ps *playerState) (hp, atk, def, energy int) {
	inst := mustInstance(b.playerTeam[b.playerIdx])
	hp, atk, def, energy = instStats(inst)
	if ps.locked > 0 {
		energy += lockBonusEner
	}
	return hp, atk, def, energy
}

func activeEnemyStats(b *battleState) (hp, atk, def, energy int) {
	return enemyStats(b.enemyTeam[b.enemyIdx], b.difficulty)
}

func targetDefending(b *battleState, isEnemy bool) bool {
	if isEnemy {
		return b.enemyDefend
	}
	return b.playerDefend
}

func setTargetDefending(b *battleState, isEnemy bool, v bool) {
	if isEnemy {
		b.enemyDefend = v
	} else {
		b.playerDefend = v
	}
}

func targetShield(b *battleState, isEnemy bool) int {
	if isEnemy {
		return b.enemyShield
	}
	return b.playerShield
}

func setTargetShield(b *battleState, isEnemy bool, v int) {
	if isEnemy {
		b.enemyShield = v
	} else {
		b.playerShield = v
	}
}

func hitTarget(b *battleState, isEnemy bool, dmg int) {
	if isEnemy {
		b.enemyHP -= dmg
	} else {
		b.playerHP -= dmg
	}
}

// GetBattle returns one player's battle read view. Status "none"
// when the player never started a battle.
func GetBattle(user address) BattleInfo {
	v := battles.Get(user.String())
	if v == nil {
		return BattleInfo{User: user, Status: "none"}
	}
	b := v.(*battleState)
	enemyChar := 0
	if b.enemyIdx < 5 {
		enemyChar = b.enemyTeam[b.enemyIdx]
	}
	return BattleInfo{
		User:       b.user,
		Difficulty: b.difficulty,
		Status:     b.status,
		Turn:       b.turn,
		TurnCount:  b.turnCount,
		PlayerHP:   b.playerHP,
		EnemyHP:    b.enemyHP,
		EnemyChar:  enemyChar,
	}
}

func battleLine(b *battleState) string {
	if b == nil {
		return "BATTLE none\n"
	}
	enemyChar := 0
	if b.enemyIdx < 5 {
		enemyChar = b.enemyTeam[b.enemyIdx]
	}
	return ufmt.Sprintf("BATTLE %s %d %d %s %d %d\n",
		b.status, b.playerHP, b.enemyHP, b.turn, b.difficulty, enemyChar)
}

func mustBattle(user address) *battleState {
	v := battles.Get(user.String())
	if v == nil {
		panic("no battle")
	}
	return v.(*battleState)
}

