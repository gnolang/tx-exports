package arena3

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// PvP: challenge-based 1v1. A creates a challenge against B's address.
// B accepts (the battle starts, A moves first) or declines. A can
// cancel while pending. Each side fights with its own 5-card deck.
// Turns alternate on chain: only the player whose turn it is can act.
// Actions are the same 1-4 as AI battles (attack, defend, skill,
// end turn), and the same damage and skill rules apply. The first side
// with no cards left loses.
//
// Results are recorded exactly once, when the battle ends: winner +1
// win and +40 XP, loser +1 loss and -10 XP (floor 0, level never
// drops). Win counting is per battle, never per card, same as AI
// battles. A locked player earns +25% XP on a win only; losses are
// flat -10.
//
// A player can hold more than one PvP battle at a time (one per
// accepted challenge). Turn ownership is enforced per battle id, so
// concurrent battles never corrupt each other.

const pvpWinXP = 40 // XP for winning a PvP battle

var (
	pvpChallenges avl.Tree // challenge id string -> *pvpChallenge
	pvpBattles    avl.Tree // challenge id string -> *pvpBattle
	nextChallenge int
)

type pvpChallenge struct {
	id         int
	challenger address
	opponent   address
	status     string // pending, accepted, declined, cancelled
}

type pvpSide struct {
	user   address
	team   [5]int
	idx    int
	hp     int
	energy int
	defend bool
	shield int
	debuff int // -ATK on this side's next attack, from Frost Arrow
}

type pvpBattle struct {
	id         int
	challenger address
	opponent   address
	status     string // active, finished
	winner     address
	turn       address
	turnCount  int
	a          pvpSide // challenger side
	b          pvpSide // opponent side
	xpAwarded  bool
}

// PvPChallengeInfo is the read view of one challenge.
type PvPChallengeInfo struct {
	ID         int
	Challenger address
	Opponent   address
	Status     string
}

// PvPBattleInfo is the read view of one PvP battle.
type PvPBattleInfo struct {
	ID         int
	Challenger address
	Opponent   address
	Status     string
	Winner     address
	Turn       address
	TurnCount  int
	AHP        int
	BHP        int
	AChar      int
	BChar      int
}

// CreateChallenge opens a 1v1 challenge against the opponent's
// address. Both sides must be registered with a deck set. No
// self-challenge, and no second pending challenge between the same
// pair in either direction.
func CreateChallenge(cur realm, opponent address) {
	runtime.AssertOriginCall()
	createChallenge(cur.Previous().Address(), opponent)
}

func createChallenge(challenger, opponent address) int {
	ch := mustPlayer(challenger)
	if !ch.deckSet {
		panic("deck not set")
	}
	op := mustPlayer(opponent)
	if !op.deckSet {
		panic("opponent deck not set")
	}
	if challenger == opponent {
		panic("cannot challenge yourself")
	}
	pvpChallenges.Iterate("", "", func(key string, value any) bool {
		c := value.(*pvpChallenge)
		if c.status != "pending" {
			return false
		}
		samePair := (c.challenger == challenger && c.opponent == opponent) ||
			(c.challenger == opponent && c.opponent == challenger)
		if samePair {
			panic("challenge already pending")
		}
		return false
	})
	id := nextChallenge
	nextChallenge++
	pvpChallenges.Set(strconv.Itoa(id), &pvpChallenge{id: id, challenger: challenger, opponent: opponent, status: "pending"})
	return id
}

// AcceptChallenge accepts a pending challenge and starts the battle.
// Only the challenged player can accept. The challenger moves first.
func AcceptChallenge(cur realm, id int) {
	runtime.AssertOriginCall()
	acceptChallenge(cur.Previous().Address(), id)
}

func acceptChallenge(user address, id int) {
	c := mustChallenge(id)
	if c.status != "pending" {
		panic("challenge not pending")
	}
	if c.opponent != user {
		panic("only the challenged player can accept")
	}
	c.status = "accepted"
	startPvPBattle(c.id, c.challenger, c.opponent)
}

// startPvPBattle opens a PvP battle between two players with decks
// set. The challenger moves first. The battle id is the caller's to
// pick: a challenged battle reuses its challenge id, a matched battle
// takes a fresh id from nextChallenge.
func startPvPBattle(id int, challenger, opponent address) {
	ch := mustPlayer(challenger)
	op := mustPlayer(opponent)
	pb := &pvpBattle{
		id:         id,
		challenger: challenger,
		opponent:   opponent,
		status:     "active",
		turn:       challenger,
	}
	pb.a = pvpSide{user: challenger, team: ch.deck}
	pb.b = pvpSide{user: opponent, team: op.deck}
	pb.a.hp, _, _, pb.a.energy = pvpSideStats(&pb.a)
	pb.b.hp, _, _, pb.b.energy = pvpSideStats(&pb.b)
	pvpBattles.Set(strconv.Itoa(id), pb)
}

// DeclineChallenge turns down a pending challenge. Only the
// challenged player can decline.
func DeclineChallenge(cur realm, id int) {
	runtime.AssertOriginCall()
	declineChallenge(cur.Previous().Address(), id)
}

func declineChallenge(user address, id int) {
	c := mustChallenge(id)
	if c.status != "pending" {
		panic("challenge not pending")
	}
	if c.opponent != user {
		panic("only the challenged player can decline")
	}
	c.status = "declined"
}

// CancelChallenge withdraws a pending challenge. Only the challenger
// can cancel.
func CancelChallenge(cur realm, id int) {
	runtime.AssertOriginCall()
	cancelChallenge(cur.Previous().Address(), id)
}

func cancelChallenge(user address, id int) {
	c := mustChallenge(id)
	if c.status != "pending" {
		panic("challenge not pending")
	}
	if c.challenger != user {
		panic("only the challenger can cancel")
	}
	c.status = "cancelled"
}

// PvPBattleAction plays one turn in a PvP battle. Only the player
// whose turn it is can act, and only while the battle is active.
// After the action the turn passes to the other side, unless the
// battle just ended.
func PvPBattleAction(cur realm, id int, action int) {
	runtime.AssertOriginCall()
	pvpBattleAction(cur.Previous().Address(), id, action)
}

func pvpBattleAction(user address, id int, action int) {
	pb := mustPvPBattle(id)
	if pb.status != "active" {
		panic("pvp battle not active")
	}
	if pb.turn != user {
		panic("not your turn")
	}
	if action < 1 || action > 4 {
		panic("invalid action")
	}
	var act, def *pvpSide
	if pb.turn == pb.challenger {
		act, def = &pb.a, &pb.b
	} else {
		act, def = &pb.b, &pb.a
	}
	applyPvPAction(pb, act, def, action)
	if pb.status != "active" {
		return
	}
	if pb.turn == pb.challenger {
		pb.turn = pb.opponent
	} else {
		pb.turn = pb.challenger
	}
	pb.turnCount++
}

// applyPvPAction resolves one side's action against the other side.
// The acting side's own debuff eats its ATK first (minimum 1), then
// clears: a debuff only bites the next attack.
func applyPvPAction(pb *pvpBattle, act, def *pvpSide, action int) {
	_, aAtk, _, _ := pvpSideStats(act)
	aAtk -= act.debuff
	if aAtk < 1 {
		aAtk = 1
	}
	act.debuff = 0
	_, _, dDef, _ := pvpSideStats(def)
	switch action {
	case 1:
		dmg, shieldLeft := calcDamage(aAtk, dDef, 10, def.defend, def.shield)
		def.shield = shieldLeft
		def.defend = false
		def.hp -= dmg
	case 2:
		act.defend = true
	case 3:
		inst := mustInstance(act.team[act.idx])
		if !inst.skill {
			panic("skill not unlocked")
		}
		if act.energy < skillCost {
			panic("not enough energy")
		}
		act.energy -= skillCost
		applyPvPSkill(pb, act, def, aAtk)
	case 4:
		// End turn: no action, the turn still passes.
	}
	if pb.status == "active" && def.hp <= 0 {
		advancePvPSide(pb, def)
	}
}

// applyPvPSkill resolves a skill use: damage skills hit the other
// side, heals and shields help the user's own side. Same skill kinds
// as AI battles.
func applyPvPSkill(pb *pvpBattle, act, def *pvpSide, aAtk int) {
	inst := mustInstance(act.team[act.idx])
	d := charDefByID(inst.charID)
	_, _, dDef, _ := pvpSideStats(def)
	switch d.skillK {
	case skillHeal:
		maxHP, _, _, _ := pvpSideStats(act)
		act.hp += d.healAmt
		if act.hp > maxHP {
			act.hp = maxHP
		}
	case skillShield:
		act.shield = d.shield
	case skillDebuff:
		dmg, shieldLeft := calcDamage(aAtk, dDef, d.mult10, def.defend, def.shield)
		def.shield = shieldLeft
		def.defend = false
		def.hp -= dmg
		def.debuff = d.debuff
	case skillDamageHeal:
		dmg, shieldLeft := calcDamage(aAtk, dDef, d.mult10, def.defend, def.shield)
		def.shield = shieldLeft
		def.defend = false
		def.hp -= dmg
		maxHP, _, _, _ := pvpSideStats(act)
		act.hp += d.healAmt
		if act.hp > maxHP {
			act.hp = maxHP
		}
	default: // skillDamage
		dmg, shieldLeft := calcDamage(aAtk, dDef, d.mult10, def.defend, def.shield)
		def.shield = shieldLeft
		def.defend = false
		def.hp -= dmg
	}
	if pb.status == "active" && def.hp <= 0 {
		advancePvPSide(pb, def)
	}
}

// advancePvPSide moves a side to its next deck card at full HP, or
// ends the battle when the side is out of cards: the other side wins.
func advancePvPSide(pb *pvpBattle, side *pvpSide) {
	side.idx++
	side.debuff = 0
	side.defend = false
	side.shield = 0
	if side.idx >= 5 {
		var winner address
		if side == &pb.a {
			winner = pb.opponent
		} else {
			winner = pb.challenger
		}
		finishPvPBattle(pb, winner)
		return
	}
	side.hp, _, _, side.energy = pvpSideStats(side)
}

// finishPvPBattle records the result exactly once: winner +1 win and
// +40 XP, loser +1 loss and -10 XP. Level never drops, XP never goes
// below 0.
func finishPvPBattle(pb *pvpBattle, winner address) {
	pb.status = "finished"
	pb.winner = winner
	if pb.xpAwarded {
		return
	}
	pb.xpAwarded = true
	var loser address
	if winner == pb.challenger {
		loser = pb.opponent
	} else {
		loser = pb.challenger
	}
	wps := mustPlayer(winner)
	lps := mustPlayer(loser)
	wps.wins++
	awardXP(wps, pvpWinXP)
	lps.losses++
	loseXP(lps, loseXPAmount)
}

// pvpSideStats returns the current max stats of a side's active card:
// base plus per-level gains, capped like every other card. A locked
// player gets +10 max energy, same as AI battles.
func pvpSideStats(side *pvpSide) (hp, atk, def, energy int) {
	inst := mustInstance(side.team[side.idx])
	hp, atk, def, energy = instStats(inst)
	ps := mustPlayer(side.user)
	if ps.locked > 0 {
		energy += lockBonusEner
	}
	return hp, atk, def, energy
}

// GetPvPChallenge returns one challenge's read view.
func GetPvPChallenge(id int) PvPChallengeInfo {
	c := mustChallenge(id)
	return PvPChallengeInfo{ID: c.id, Challenger: c.challenger, Opponent: c.opponent, Status: c.status}
}

// ListPvPChallenges returns every challenge involving one address,
// pending first, then the rest in id order.
func ListPvPChallenges(user address) []PvPChallengeInfo {
	out := []PvPChallengeInfo{}
	pvpChallenges.Iterate("", "", func(key string, value any) bool {
		c := value.(*pvpChallenge)
		if c.challenger == user || c.opponent == user {
			out = append(out, PvPChallengeInfo{ID: c.id, Challenger: c.challenger, Opponent: c.opponent, Status: c.status})
		}
		return false
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			if out[j].Status != "pending" || out[j-1].Status == "pending" {
				break
			}
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// GetPvPBattle returns one PvP battle's read view. Status "none"
// when the challenge never started a battle.
func GetPvPBattle(id int) PvPBattleInfo {
	v := pvpBattles.Get(strconv.Itoa(id))
	if v == nil {
		return PvPBattleInfo{ID: id, Status: "none"}
	}
	pb := v.(*pvpBattle)
	aChar, bChar := 0, 0
	if pb.a.idx < 5 {
		aChar = mustInstance(pb.a.team[pb.a.idx]).charID
	}
	if pb.b.idx < 5 {
		bChar = mustInstance(pb.b.team[pb.b.idx]).charID
	}
	return PvPBattleInfo{
		ID:         pb.id,
		Challenger: pb.challenger,
		Opponent:   pb.opponent,
		Status:     pb.status,
		Winner:     pb.winner,
		Turn:       pb.turn,
		TurnCount:  pb.turnCount,
		AHP:        pb.a.hp,
		BHP:        pb.b.hp,
		AChar:      aChar,
		BChar:      bChar,
	}
}

// renderPvPChallenges renders every challenge involving one address,
// pending first, plus a QUEUEWAITING line when the player is in the
// Quick Match line. "PVPCH none" when the player has no challenges
// and is not waiting.
func renderPvPChallenges(user address) string {
	out := ""
	for _, c := range ListPvPChallenges(user) {
		out += ufmt.Sprintf("PVPCH %d %s %s %s\n", c.ID, c.Challenger.String(), c.Opponent.String(), c.Status)
	}
	if pos := queuePosition(user); pos > 0 {
		out += ufmt.Sprintf("QUEUEWAITING %s %d\n", user.String(), pos)
	}
	if out == "" {
		return "PVPCH none\n"
	}
	return out
}

// renderPvPBattle renders one PvP battle by challenge id.
func renderPvPBattle(id int) string {
	v := pvpBattles.Get(strconv.Itoa(id))
	if v == nil {
		return "PVPBATTLE none\n"
	}
	return pvpBattleLine(v.(*pvpBattle))
}

// pvpBattleLine renders one PvP battle for Render("pvpbattle/<id>").
// The winner field is "-" while the battle is still active.
func pvpBattleLine(pb *pvpBattle) string {
	if pb == nil {
		return "PVPBATTLE none\n"
	}
	winner := "-"
	if pb.status == "finished" {
		winner = pb.winner.String()
	}
	aChar, bChar := 0, 0
	if pb.a.idx < 5 {
		aChar = mustInstance(pb.a.team[pb.a.idx]).charID
	}
	if pb.b.idx < 5 {
		bChar = mustInstance(pb.b.team[pb.b.idx]).charID
	}
	return ufmt.Sprintf("PVPBATTLE %d %s %s %d %d %d %d %d %s\n",
		pb.id, pb.status, pb.turn.String(), pb.a.hp, pb.b.hp, aChar, bChar, pb.turnCount, winner)
}

func mustChallenge(id int) *pvpChallenge {
	v := pvpChallenges.Get(strconv.Itoa(id))
	if v == nil {
		panic("unknown challenge")
	}
	return v.(*pvpChallenge)
}

func mustPvPBattle(id int) *pvpBattle {
	v := pvpBattles.Get(strconv.Itoa(id))
	if v == nil {
		panic("no pvp battle")
	}
	return v.(*pvpBattle)
}
