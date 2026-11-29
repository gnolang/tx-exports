// BATTLE BLACKJACK. Two fighters face off, each with HP. A match is a
// series of rounds, at most 10. Each round is one blackjack hand drawn
// from ONE shared 52-card deck, the deck counter falls with every draw
// and a fresh deck is shuffled in when it runs out mid-match. Turns
// alternate. On your turn you may DRAW a card, play a SKILL card (costs
// SP), or HOLD to lock your total. Round winner is closest to 21
// without busting and deals damage to the loser. Damage grows per
// round: base 10 times the round number, so round 1 hits for 10, round
// 2 for 20, round 3 for 30, and so on. First to drop the opponent HP
// to 0 wins the match.
//
// TIE RULE. If nobody's HP hits 0 by round 10, the player with more HP
// wins; equal HP is a DRAW. A round where both players bust, or both
// hold with equal totals, is a round draw: no damage, next round. In
// PvP a match draw refunds both stakes in full, no fee.
//
// SKILLS. Every player picks 3 skill cards before a match, from 6
// original skills. SP starts at 52 per match. 1 Power Surge, 10 SP:
// +3 to your hand total this round. 2 Heavy Draw, 8 SP: force the
// opponent to draw a card now. 3 Iron Guard, 12 SP: halve the damage
// you take this round. 4 Second Wind, 14 SP: discard your lowest card
// and draw a new one. 5 Quick Jab, 6 SP: deal 5 damage to the
// opponent HP now. 6 Adrenaline, 10 SP: restore 10 of your own HP now.
//
// WORLD MAP. PvE campaign, 6 zones, 9 stages each, 54 stages total.
// Zone names are original: Dust Circuit, Lantern Row, Tidebreak Docks,
// Ember Foundry, Cloudspire Steps, Midnight Bazaar. Each stage is an
// AI opponent with scaling HP. Higher stages stand on a lower
// threshold and start using skills. Beating a stage unlocks the next;
// progress is saved on chain per player.
//
// PVP. Quick Match queue, GNOT stake tiers 1, 5 or 10, matched only
// within a tier, stakes escrowed in the realm. Winner of the MATCH
// (HP to 0) takes 90% of the pot, the builder takes 10% on
// resolution. Draw refunds both stakes in full, no fee. Timeout 600
// blocks, ClaimTimeout gives the pot to the player who finished.
// 1 win per match.
//
// WHAT STAYS from the old blackjack realm: the 11 fighters, milestone
// rewards (L20 10, L50 20, L70 30, L90 40, L100 50 GNOT plus fighter
// 11 at 100, one-time each, pot-gated, never pay from nothing), BJ
// level at 20 XP per level. BJ XP now comes from battles: round win
// +10, match win +40. Level 20 needs 380 XP, reachable in roughly
// 30 to 50 hands, same as before. Fighter unlocks: Rare 5, Epic 10,
// Legendary 20.
//
// Randomness is demo-grade: the deck shuffle is seeded from block
// height plus the player address plus the battle id. Height is
// public, so it is predictable. Good enough for testnet, never for
// real money.
//
// Testnet only. No real money. PvP stakes are testnet GNOT only.
//
// Caller identity: every tx function reads the caller from
// cur.Previous().Address(), never from a frontend-supplied address.
// Payments are verified with unsafe.OriginSend() paired with
// cur.Previous().IsUserCall(), per the stdlib security guidance.
package battle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	xpPerLevel   = 20 // XP to go from level n to n+1, flat
	xpRoundWin   = 10
	xpMatchWin   = 40
	xpPvpLoss    = 10
	xpDraw       = 10
	startSP      = 52 // SP per match
	maxRounds    = 10
	baseDamage   = 10 // times the round number
	playerMaxHP  = 100
	pvpTimeout   = 600 // blocks a PvP match may stay unfinished
	builderFeePct = 10 // percent of a PvP pot paid to the builder
	builderAddrStr = "g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j"
	zonesCount   = 6
	stagesPerZone = 9
	totalStages  = 54
)

var builderAddr = address(builderAddrStr)

var milestonePot int64 // ugnot seeded by the builder, pays milestones only

type playerState struct {
	user       address
	level      int
	xp         int64 // lifetime BJ XP, drives level and leaderboard
	fighter    int
	unlocked   map[int]bool
	claimed    map[int]bool // milestone level -> claimed
	skills     [3]int // chosen skill loadout, 3 of the 6 skills
	battles    int
	roundWins  int
	matchWins  int
	aiWins     int // campaign match wins
	pvpWins    int
	pvpLosses  int
	cleared    int // stages cleared, 0..54; stage idx is open when idx <= cleared
}

var players = map[string]*playerState{}

// fighterDef is the static table of the 11 fighters. Commons 1-3
// are the starter pool. Rares unlock at level 5, Epics at 10,
// Legendary at 20. Fighter 11 unlocks only at level 100, through
// the level 100 milestone claim.
type fighterDef struct {
	id     int
	name   string
	title  string
	rarity string
}

func fighterDefByID(id int) fighterDef {
	switch id {
	case 1:
		return fighterDef{1, "Daichi Mori", "Iron Fist", "Common"}
	case 2:
		return fighterDef{2, "Yuna Hayate", "Swift Gale", "Common"}
	case 3:
		return fighterDef{3, "Takeshi Goro", "Stone Wall", "Common"}
	case 4:
		return fighterDef{4, "Sakura Hana", "Blossom Blade", "Rare"}
	case 5:
		return fighterDef{5, "Kenta Rai", "Thunder Step", "Rare"}
	case 6:
		return fighterDef{6, "Mika Tsukino", "Silent Moon", "Rare"}
	case 7:
		return fighterDef{7, "Haruto Kagura", "Crimson Dragon", "Epic"}
	case 8:
		return fighterDef{8, "Aiko Shiro", "Frost Lotus", "Epic"}
	case 9:
		return fighterDef{9, "Shin Kurogane", "Shadow Fang", "Epic"}
	case 10:
		return fighterDef{10, "Sora Amakaze", "Heavenly Storm", "Legendary"}
	case 11:
		return fighterDef{11, "Renji Aozora", "Azure Phoenix", "Epic"}
	}
	panic("unknown fighter")
}

func unlockLevel(id int) int {
	switch {
	case id >= 1 && id <= 3:
		return 1
	case id >= 4 && id <= 6:
		return 5
	case id >= 7 && id <= 9:
		return 10
	case id == 10:
		return 20
	case id == 11:
		return 100
	}
	panic("unknown fighter")
}

// levelFor returns the level for a lifetime XP total. Level n to
// n+1 needs 20 XP, so reaching level L needs 20*(L-1) total.
func levelFor(total int64) int {
	return int(total/int64(xpPerLevel)) + 1
}

func milestoneReward(level int) int64 {
	switch level {
	case 20:
		return 10_000_000
	case 50:
		return 20_000_000
	case 70:
		return 30_000_000
	case 90:
		return 40_000_000
	case 100:
		return 50_000_000
	}
	panic("no milestone at this level")
}

func isMilestoneLevel(level int) bool {
	return level == 20 || level == 50 || level == 70 || level == 90 || level == 100
}

func findPlayer(user address) *playerState {
	return players[user.String()]
}

func mustPlayer(user address) *playerState {
	ps := findPlayer(user)
	if ps == nil {
		panic("not registered")
	}
	return ps
}

func addXP(ps *playerState, amount int64) {
	ps.xp += amount
	ps.level = levelFor(ps.xp)
}

// Register picks 1 of the 3 Common starters for free.
func Register(cur realm, starterID int) {
	runtime.AssertOriginCall()
	register(cur.Previous().Address(), starterID)
}

func register(user address, starterID int) {
	if starterID < 1 || starterID > 3 {
		panic("pick a starter fighter (1-3)")
	}
	if findPlayer(user) != nil {
		panic("already registered")
	}
	ps := &playerState{
		user:     user,
		level:    1,
		fighter:  starterID,
		unlocked: map[int]bool{1: true, 2: true, 3: true},
		claimed:  map[int]bool{},
		skills:   [3]int{1, 2, 3},
	}
	players[user.String()] = ps
}

// SeedPot adds the sent GNOT to the milestone pot. Anyone may seed,
// the pot only ever pays milestones.
func SeedPot(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	seedPot(unsafe.OriginSend())
}

func seedPot(sent chain.Coins) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("seed with a positive ugnot payment")
	}
	milestonePot += sent[0].Amount
}

// ClaimMilestone claims a one-time GNOT reward for reaching a
// milestone level. Panics when the pot cannot cover the reward.
// Returns the reward in ugnot; the tx wrapper sends it.
func ClaimMilestone(cur realm, level int) {
	runtime.AssertOriginCall()
	amt := claimMilestone(cur.Previous().Address(), level)
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	}
}

func claimMilestone(user address, level int) int64 {
	if !isMilestoneLevel(level) {
		panic("no milestone at this level")
	}
	ps := mustPlayer(user)
	if ps.level < level {
		panic("level too low for this milestone")
	}
	if ps.claimed[level] {
		panic("milestone already claimed")
	}
	reward := milestoneReward(level)
	if milestonePot < reward {
		panic("milestone pot is empty, try again later")
	}
	ps.claimed[level] = true
	milestonePot -= reward
	if level == 100 {
		ps.unlocked[11] = true
	}
	return reward
}

// UnlockFighter unlocks a fighter once the level threshold is met.
func UnlockFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	unlockFighter(cur.Previous().Address(), id)
}

func unlockFighter(user address, id int) {
	if id < 1 || id > 11 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if ps.level < unlockLevel(id) {
		panic("level too low to unlock this fighter")
	}
	ps.unlocked[id] = true
}

// SwitchFighter changes the active fighter. Free once unlocked.
func SwitchFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	switchFighter(cur.Previous().Address(), id)
}

func switchFighter(user address, id int) {
	if id < 1 || id > 11 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if !ps.unlocked[id] {
		panic("fighter not unlocked yet")
	}
	ps.fighter = id
}

// ---- Skills ----

type skillDef struct {
	id   int
	name string
	cost int
}

func skillDefByID(id int) skillDef {
	switch id {
	case 1:
		return skillDef{1, "PowerSurge", 10}
	case 2:
		return skillDef{2, "HeavyDraw", 8}
	case 3:
		return skillDef{3, "IronGuard", 12}
	case 4:
		return skillDef{4, "SecondWind", 14}
	case 5:
		return skillDef{5, "QuickJab", 6}
	case 6:
		return skillDef{6, "Adrenaline", 10}
	}
	panic("unknown skill")
}

func skillCost(id int) int {
	return skillDefByID(id).cost
}

// SetSkills picks the 3 skill cards for the next matches. The 3
// must be distinct, each 1 to 6.
func SetSkills(cur realm, s1 int, s2 int, s3 int) {
	runtime.AssertOriginCall()
	setSkills(cur.Previous().Address(), s1, s2, s3)
}

func setSkills(user address, s1 int, s2 int, s3 int) {
	ps := mustPlayer(user)
	for _, s := range []int{s1, s2, s3} {
		if s < 1 || s > 6 {
			panic("skill must be 1 to 6")
		}
	}
	if s1 == s2 || s1 == s3 || s2 == s3 {
		panic("pick 3 different skills")
	}
	ps.skills = [3]int{s1, s2, s3}
}

func hasSkill(loadout [3]int, id int) bool {
	return loadout[0] == id || loadout[1] == id || loadout[2] == id
}

// ---- World map ----

func zoneName(zone int) string {
	switch zone {
	case 1:
		return "Dust Circuit"
	case 2:
		return "Lantern Row"
	case 3:
		return "Tidebreak Docks"
	case 4:
		return "Ember Foundry"
	case 5:
		return "Cloudspire Steps"
	case 6:
		return "Midnight Bazaar"
	}
	panic("zone must be 1 to 6")
}

// stageIndex numbers stages 0 to 53 across the whole map.
func stageIndex(zone int, stage int) int {
	if zone < 1 || zone > zonesCount {
		panic("zone must be 1 to 6")
	}
	if stage < 1 || stage > stagesPerZone {
		panic("stage must be 1 to 9")
	}
	return (zone-1)*stagesPerZone + (stage - 1)
}

func zoneOf(idx int) int {
	return idx/stagesPerZone + 1
}

func stageOf(idx int) int {
	return idx%stagesPerZone + 1
}

// aiMaxHP grows with the stage: 70 at 1-1, up to 335 at 6-9.
func aiMaxHP(idx int) int {
	return 70 + idx*5
}

// aiStandAt is the total the AI stands on: 17 on early stages, 16
// from stage 19, 15 from stage 37. Lower means the AI draws more
// and busts more, but also wins more rounds it would have lost.
func aiStandAt(idx int) int {
	return 17 - minInt(2, idx/18)
}

// aiUsesSkills from stage 19 onward (zones 3 and up).
func aiUsesSkills(idx int) bool {
	return idx >= 18
}

func aiFighter(idx int) int {
	return idx%11 + 1
}

func minInt(a int, b int) int {
	if a < b {
		return a
	}
	return b
}

// ---- Cards and deck ----

// cardRank returns 1 for Ace, 11 Jack, 12 Queen, 13 King.
func cardRank(card int) int {
	return card%13 + 1
}

func cardValue(card int) int {
	r := cardRank(card)
	if r == 1 {
		return 11
	}
	if r >= 11 {
		return 10
	}
	return r
}

// handValue returns the best total: highest total at or under 21,
// otherwise the lowest total over 21.
func handValue(cards []int) int {
	total := 0
	aces := 0
	for _, c := range cards {
		total += cardValue(c)
		if cardRank(c) == 1 {
			aces++
		}
	}
	for total > 21 && aces > 0 {
		total -= 10
		aces--
	}
	return total
}

// shuffleSeed mixes block height, an address and a battle id into a
// shuffle seed. Demo-grade randomness, documented in the header.
func shuffleSeed(height int64, user address, id int) int64 {
	seed := height*7919 + int64(id)*104729 + 17
	s := user.String()
	for i := 0; i < len(s); i++ {
		seed = seed*31 + int64(s[i])
	}
	if seed < 0 {
		seed = -seed
	}
	return seed + 1
}

// shuffleDeck Fisher-Yates shuffles a fresh 52-card deck with a
// small LCG, so tests and chain runs agree on the same seed.
func shuffleDeck(seed int64) []int {
	deck := make([]int, 52)
	for i := range deck {
		deck[i] = i
	}
	state := seed % 2147483648
	if state <= 0 {
		state += 2147483647
	}
	for i := 51; i > 0; i-- {
		state = (state*1103515245 + 12345) % 2147483648
		j := int(state % int64(i+1))
		deck[i], deck[j] = deck[j], deck[i]
	}
	return deck
}

// ---- Battles ----

type battle struct {
	id        int
	mode      string // campaign, pvp
	status    string // active, finished
	round     int
	p1        address
	p2        address // pvp only; campaign uses the AI side
	aiFighter int    // campaign only
	zone      int
	stage     int
	tier      int64 // pvp only, ugnot staked per player
	pot       int64 // pvp only, 2 x tier
	p1HP      int
	p2HP      int
	p1MaxHP   int
	p2MaxHP   int
	deck      []int
	deckIdx   int
	reshuffles int
	p1Cards   []int
	p2Cards   []int
	p1Bonus   int // Power Surge +3 this round
	p2Bonus   int
	p1Shield  bool // Iron Guard this round
	p2Shield  bool
	p1Surge   bool // surge already used this round
	p2Surge   bool
	p1SP      int
	p2SP      int
	p1Skills  [3]int
	p2Skills  [3]int
	p1Done    bool // held or busted this round
	p2Done    bool
	turn      address // pvp only; campaign always p1
	winner    address // pvp winner; campaign: p1 when the player wins
	draw      bool
	deadline  int64 // pvp only
	paid      bool
}

var battles = map[string]*battle{}
var nextBattle int

func findBattle(id int) *battle {
	return battles[strconv.Itoa(id)]
}

func mustBattle(id int) *battle {
	b := findBattle(id)
	if b == nil {
		panic("no such battle")
	}
	return b
}

func activeBattleFor(user address) *battle {
	for _, b := range battles {
		if b.status == "active" && (b.p1 == user || b.p2 == user) {
			return b
		}
	}
	return nil
}

// drawFromDeck draws one card from the shared deck, shuffling a
// fresh deck in when the current one runs out mid-match.
func drawFromDeck(b *battle, height int64) int {
	if b.deckIdx >= len(b.deck) {
		b.deck = shuffleDeck(shuffleSeed(height, b.p1, b.id*1000+b.reshuffles+7))
		b.deckIdx = 0
		b.reshuffles++
	}
	c := b.deck[b.deckIdx]
	b.deckIdx++
	return c
}

func p1Total(b *battle) int {
	return handValue(b.p1Cards) + b.p1Bonus
}

func p2Total(b *battle) int {
	return handValue(b.p2Cards) + b.p2Bonus
}

func newBattle(p1 address, height int64) *battle {
	id := nextBattle
	nextBattle++
	b := &battle{
		id:      id,
		status:  "active",
		round:   1,
		p1:      p1,
		p1HP:    playerMaxHP,
		p1MaxHP: playerMaxHP,
		p1SP:    startSP,
		p2SP:    startSP,
		turn:    p1,
		deck:    shuffleDeck(shuffleSeed(height, p1, id)),
	}
	battles[strconv.Itoa(id)] = b
	return b
}

// dealRound deals 2 cards each from the shared deck, which keeps
// running across rounds until it is exhausted.
func dealRound(b *battle, height int64) {
	b.p1Cards = []int{drawFromDeck(b, height), drawFromDeck(b, height)}
	b.p2Cards = []int{drawFromDeck(b, height), drawFromDeck(b, height)}
	b.p1Bonus = 0
	b.p2Bonus = 0
	b.p1Shield = false
	b.p2Shield = false
	b.p1Surge = false
	b.p2Surge = false
	b.p1Done = false
	b.p2Done = false
}

// dealRound deals 2 cards each from the shared deck, which keeps
// running across rounds until it is exhausted. A 21 at the deal
// does not auto-resolve: the player just holds, drawing on 21
// always busts, so holding is the only sane move.

// StartCampaignBattle opens a campaign battle on one stage. The
// stage must be unlocked: stage index 0 is always open, any later
// stage needs the previous stage cleared. Returns the battle id.
func StartCampaignBattle(cur realm, zone int, stage int) {
	runtime.AssertOriginCall()
	startCampaignBattle(cur.Previous().Address(), zone, stage, runtime.ChainHeight())
}

func startCampaignBattle(user address, zone int, stage int, height int64) int {
	ps := mustPlayer(user)
	if activeBattleFor(user) != nil {
		panic("finish your current battle first")
	}
	idx := stageIndex(zone, stage)
	if idx > ps.cleared {
		panic("stage is locked, clear the previous stage first")
	}
	b := newBattle(user, height)
	b.mode = "campaign"
	b.zone = zone
	b.stage = stage
	b.aiFighter = aiFighter(idx)
	b.p2HP = aiMaxHP(idx)
	b.p2MaxHP = aiMaxHP(idx)
	b.p1Skills = ps.skills
	b.p2Skills = ps.skills
	dealRound(b, height)
	ps.battles++
	return b.id
}

// aiPlayAndResolve plays the AI turn, then resolves the round. The
// AI draws until its stand threshold. On stages 19 and up it uses
// Power Surge once per round when its total is 13 or less.
func aiPlayAndResolve(b *battle, height int64) []payout {
	idx := stageIndex(b.zone, b.stage)
	standAt := aiStandAt(idx)
	for p2Total(b) < standAt {
		if aiUsesSkills(idx) && !b.p2Surge && p2Total(b) <= 13 && b.p2SP >= skillCost(1) {
			b.p2Bonus += 3
			b.p2SP -= skillCost(1)
			b.p2Surge = true
			continue
		}
		b.p2Cards = append(b.p2Cards, drawFromDeck(b, height))
		if p2Total(b) > 21 {
			break
		}
	}
	b.p2Done = true
	return resolveRound(b, height)
}

// roundWinner returns 1 when p1 wins the round, 2 when p2 wins,
// 0 for a round draw. Both busting, or equal totals, is a draw.
func roundWinner(b *battle) int {
	t1 := p1Total(b)
	t2 := p2Total(b)
	bust1 := t1 > 21
	bust2 := t2 > 21
	if bust1 && bust2 {
		return 0
	}
	if bust1 {
		return 2
	}
	if bust2 {
		return 1
	}
	if t1 > t2 {
		return 1
	}
	if t2 > t1 {
		return 2
	}
	return 0
}

// resolveRound settles one round: damage, round XP, then either the
// next round or the end of the match. Damage is base 10 times the
// round number. A shield halves the damage the shielded side takes.
func resolveRound(b *battle, height int64) []payout {
	w := roundWinner(b)
	if w == 1 {
		dmg := baseDamage * b.round
		if b.p2Shield {
			dmg = dmg / 2
			if dmg < 1 {
				dmg = 1
			}
		}
		b.p2HP -= dmg
		awardRoundWin(b, b.p1)
	} else if w == 2 {
		dmg := baseDamage * b.round
		if b.p1Shield {
			dmg = dmg / 2
			if dmg < 1 {
				dmg = 1
			}
		}
		b.p1HP -= dmg
		awardRoundWin(b, b.p2)
	}
	// Match end: HP to 0, or round 10 done with no knockout.
	if b.p1HP <= 0 && b.p2HP <= 0 {
		// Both dropped to 0 on the same round: more HP wins is
		// impossible, this is a draw.
		return finishBattle(b, address(""), true)
	}
	if b.p1HP <= 0 {
		if b.mode == "campaign" {
			return finishBattle(b, address(""), false)
		}
		return finishBattle(b, b.p2, false)
	}
	if b.p2HP <= 0 {
		return finishBattle(b, b.p1, false)
	}
	if b.round >= maxRounds {
		if b.p1HP > b.p2HP {
			return finishBattle(b, b.p1, false)
		}
		if b.p2HP > b.p1HP {
			if b.mode == "campaign" {
				return finishBattle(b, address(""), false)
			}
			return finishBattle(b, b.p2, false)
		}
		return finishBattle(b, address(""), true)
	}
	// Next round, same deck, same SP, fresh hands.
	b.round++
	dealRound(b, height)
	if b.mode == "pvp" {
		// First turn alternates per round.
		if b.round%2 == 1 {
			b.turn = b.p1
		} else {
			b.turn = b.p2
		}
	} else {
		b.turn = b.p1
	}
	return nil
}

func awardRoundWin(b *battle, who address) {
	if b.mode == "campaign" {
		if who == b.p1 {
			ps := mustPlayer(b.p1)
			ps.roundWins++
			addXP(ps, xpRoundWin)
		}
		return
	}
	ps := mustPlayer(who)
	ps.roundWins++
	addXP(ps, xpRoundWin)
}

// finishBattle ends a match exactly once, awards match XP and
// stage unlocks, and returns the payout list for the tx wrapper to
// send. Campaign battles pay nothing. A PvP winner takes 90% of
// the pot and the builder takes 10%; a draw refunds both stakes
// in full, no fee.
func finishBattle(b *battle, winner address, draw bool) []payout {
	if b.status != "active" {
		return nil
	}
	b.status = "finished"
	b.winner = winner
	b.draw = draw
	b.paid = true
	if b.mode == "campaign" {
		ps := mustPlayer(b.p1)
		if draw {
			addXP(ps, xpDraw)
			return nil
		}
		if winner == b.p1 {
			ps.matchWins++
			ps.aiWins++
			addXP(ps, xpMatchWin)
			idx := stageIndex(b.zone, b.stage)
			if idx == ps.cleared && ps.cleared < totalStages {
				ps.cleared++
			}
		}
		return nil
	}
	if draw {
		addXP(mustPlayer(b.p1), xpDraw)
		addXP(mustPlayer(b.p2), xpDraw)
		return []payout{{b.p1, tierStake(b.tier)}, {b.p2, tierStake(b.tier)}}
	}
	var loser address
	if winner == b.p1 {
		loser = b.p2
	} else {
		loser = b.p1
	}
	wps := mustPlayer(winner)
	lps := mustPlayer(loser)
	wps.matchWins++
	wps.pvpWins++
	lps.pvpLosses++
	addXP(wps, xpMatchWin)
	addXP(lps, xpPvpLoss)
	fee := b.pot * builderFeePct / 100
	return []payout{{winner, b.pot - fee}, {builderAddr, fee}}
}

type payout struct {
	to  address
	amt int64
}

func sendPayouts(cur realm, list []payout) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, p := range list {
		if p.amt > 0 {
			b.SendCoins(cur.Address(), p.to, chain.Coins{{"ugnot", p.amt}})
		}
	}
}

// DrawCard draws one card for the caller in a battle. Bust loses
// the round at once, 21 stands automatically.
func DrawCard(cur realm, id int) {
	runtime.AssertOriginCall()
	p := drawCard(cur.Previous().Address(), id, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func drawCard(user address, id int, height int64) []payout {
	b := mustBattle(id)
	if b.status != "active" {
		panic("battle is not active")
	}
	if b.mode == "pvp" && b.turn != user {
		panic("not your turn")
	}
	if b.mode == "campaign" && user != b.p1 {
		panic("not your battle")
	}
	if user == b.p1 {
		if b.p1Done {
			panic("you already held this round")
		}
		b.p1Cards = append(b.p1Cards, drawFromDeck(b, height))
		if p1Total(b) > 21 || p1Total(b) == 21 {
			b.p1Done = true
			return advanceAfterDone(b, user, height)
		}
		return passTurn(b, user)
	}
	if b.p2Done {
		panic("you already held this round")
	}
	b.p2Cards = append(b.p2Cards, drawFromDeck(b, height))
	if p2Total(b) > 21 || p2Total(b) == 21 {
		b.p2Done = true
		return advanceAfterDone(b, user, height)
	}
	return passTurn(b, user)
}

// passTurn hands the turn to the other player in PvP. In campaign
// the turn never leaves the player.
func passTurn(b *battle, user address) []payout {
	if b.mode != "pvp" {
		return nil
	}
	if user == b.p1 {
		if !b.p2Done {
			b.turn = b.p2
		}
	} else {
		if !b.p1Done {
			b.turn = b.p1
		}
	}
	return nil
}

// advanceAfterDone runs after a player holds or busts: in campaign
// the AI plays and the round resolves, unless the player already
// busted, in which case the round resolves at once and the AI does
// not draw; in PvP the turn passes, and when both sides are done
// the round resolves.
func advanceAfterDone(b *battle, user address, height int64) []payout {
	if b.mode == "campaign" {
		if p1Total(b) > 21 {
			return resolveRound(b, height)
		}
		return aiPlayAndResolve(b, height)
	}
	if b.p1Done && b.p2Done {
		return resolveRound(b, height)
	}
	return passTurn(b, user)
}

// PlaySkill plays one skill card from the caller's loadout. Costs
// SP, checked against the 52 SP per match.
func PlaySkill(cur realm, id int, skillID int) {
	runtime.AssertOriginCall()
	p := playSkill(cur.Previous().Address(), id, skillID, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func playSkill(user address, id int, skillID int, height int64) []payout {
	b := mustBattle(id)
	if b.status != "active" {
		panic("battle is not active")
	}
	if b.mode == "pvp" && b.turn != user {
		panic("not your turn")
	}
	if b.mode == "campaign" && user != b.p1 {
		panic("not your battle")
	}
	if skillID < 1 || skillID > 6 {
		panic("skill must be 1 to 6")
	}
	isP1 := user == b.p1
	var loadout [3]int
	var sp int
	if isP1 {
		loadout = b.p1Skills
		sp = b.p1SP
	} else {
		loadout = b.p2Skills
		sp = b.p2SP
	}
	if !hasSkill(loadout, skillID) {
		panic("skill is not in your loadout")
	}
	cost := skillCost(skillID)
	if sp < cost {
		panic("not enough SP for that skill")
	}
	// Power Surge and Iron Guard work once per round each.
	if skillID == 1 && ((isP1 && b.p1Surge) || (!isP1 && b.p2Surge)) {
		panic("Power Surge already used this round")
	}
	if skillID == 3 && ((isP1 && b.p1Shield) || (!isP1 && b.p2Shield)) {
		panic("Iron Guard already up this round")
	}
	if isP1 {
		b.p1SP -= cost
	} else {
		b.p2SP -= cost
	}
	switch skillID {
	case 1: // Power Surge: +3 to your hand total this round.
		if isP1 {
			b.p1Bonus += 3
			b.p1Surge = true
		} else {
			b.p2Bonus += 3
			b.p2Surge = true
		}
	case 2: // Heavy Draw: opponent draws a card now.
		var p []payout
		if isP1 {
			p = heavyDraw(b, false, height)
		} else {
			p = heavyDraw(b, true, height)
		}
		if p != nil {
			return p
		}
		return passTurn(b, user)
	case 3: // Iron Guard: halve damage you take this round.
		if isP1 {
			b.p1Shield = true
		} else {
			b.p2Shield = true
		}
	case 4: // Second Wind: discard your lowest card, draw a new one.
		if isP1 {
			if len(b.p1Cards) < 1 {
				panic("no card to discard")
			}
			b.p1Cards = discardLowest(b.p1Cards)
			b.p1Cards = append(b.p1Cards, drawFromDeck(b, height))
			if p1Total(b) > 21 || p1Total(b) == 21 {
				b.p1Done = true
				return advanceAfterDone(b, user, height)
			}
		} else {
			if len(b.p2Cards) < 1 {
				panic("no card to discard")
			}
			b.p2Cards = discardLowest(b.p2Cards)
			b.p2Cards = append(b.p2Cards, drawFromDeck(b, height))
			if p2Total(b) > 21 || p2Total(b) == 21 {
				b.p2Done = true
				return advanceAfterDone(b, user, height)
			}
		}
	case 5: // Quick Jab: 5 damage to the opponent HP now.
		if isP1 {
			b.p2HP -= 5
			if b.p2HP <= 0 {
				return finishBattle(b, b.p1, false)
			}
		} else {
			b.p1HP -= 5
			if b.p1HP <= 0 {
				if b.mode == "campaign" {
					return finishBattle(b, address(""), false)
				}
				return finishBattle(b, b.p2, false)
			}
		}
	case 6: // Adrenaline: restore 10 of your own HP now.
		if isP1 {
			b.p1HP += 10
			if b.p1HP > b.p1MaxHP {
				b.p1HP = b.p1MaxHP
			}
		} else {
			b.p2HP += 10
			if b.p2HP > b.p2MaxHP {
				b.p2HP = b.p2MaxHP
			}
		}
	}
	return passTurn(b, user)
}

// heavyDraw forces the side given by targetIsP1 to draw. If that
// side busts, it is done; in campaign a busted AI resolves the
// round at once, in PvP both done resolves the round.
func heavyDraw(b *battle, targetIsP1 bool, height int64) []payout {
	if targetIsP1 {
		b.p1Cards = append(b.p1Cards, drawFromDeck(b, height))
		if p1Total(b) > 21 {
			b.p1Done = true
			if b.mode == "campaign" {
				return resolveRound(b, height)
			}
			if b.p1Done && b.p2Done {
				return resolveRound(b, height)
			}
			b.turn = b.p2
			return nil
		}
	} else {
		b.p2Cards = append(b.p2Cards, drawFromDeck(b, height))
		if p2Total(b) > 21 {
			b.p2Done = true
			if b.mode == "campaign" {
				return resolveRound(b, height)
			}
			if b.p1Done && b.p2Done {
				return resolveRound(b, height)
			}
			return nil
		}
	}
	return nil
}

// discardLowest removes the lowest value card from a hand.
func discardLowest(cards []int) []int {
	low := 0
	for i := 1; i < len(cards); i++ {
		if cardValue(cards[i]) < cardValue(cards[low]) {
			low = i
		}
	}
	out := []int{}
	for i, c := range cards {
		if i != low {
			out = append(out, c)
		}
	}
	return out
}

// Hold locks the caller's total for this round.
func Hold(cur realm, id int) {
	runtime.AssertOriginCall()
	p := hold(cur.Previous().Address(), id, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func hold(user address, id int, height int64) []payout {
	b := mustBattle(id)
	if b.status != "active" {
		panic("battle is not active")
	}
	if b.mode == "pvp" && b.turn != user {
		panic("not your turn")
	}
	if b.mode == "campaign" && user != b.p1 {
		panic("not your battle")
	}
	if user == b.p1 {
		if b.p1Done {
			panic("you already held this round")
		}
		b.p1Done = true
	} else {
		if b.p2Done {
			panic("you already held this round")
		}
		b.p2Done = true
	}
	return advanceAfterDone(b, user, height)
}

// ---- PvP ----

var queue1 []address
var queue5 []address
var queue10 []address

func tierStake(tier int64) int64 {
	switch tier {
	case 1:
		return 1_000_000
	case 5:
		return 5_000_000
	case 10:
		return 10_000_000
	}
	panic("tier must be 1, 5 or 10 GNOT")
}

func queueFor(tier int64) *[]address {
	switch tier {
	case 1:
		return &queue1
	case 5:
		return &queue5
	case 10:
		return &queue10
	}
	panic("tier must be 1, 5 or 10 GNOT")
}

func inQueue(user address) bool {
	for _, q := range queue1 {
		if q == user {
			return true
		}
	}
	for _, q := range queue5 {
		if q == user {
			return true
		}
	}
	for _, q := range queue10 {
		if q == user {
			return true
		}
	}
	return false
}

func activePvPFor(user address) *battle {
	for _, b := range battles {
		if b.status == "active" && b.mode == "pvp" && (b.p1 == user || b.p2 == user) {
			return b
		}
	}
	return nil
}

// JoinQueue joins the Quick Match queue for one tier, staking the
// tier amount in GNOT, sent with the call. When a second player
// joins the same tier, the two are matched at once and the battle
// starts. Returns the battle id when matched, -1 while waiting.
// The tx wrapper sends the stake only when the caller actually
// joins; a match start needs no extra payment.
func JoinQueue(cur realm, tier int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	_, p := joinQueue(cur.Previous().Address(), tier, unsafe.OriginSend(), runtime.ChainHeight())
	sendPayouts(cur, p)
}

func joinQueue(user address, tier int64, sent chain.Coins, height int64) (int, []payout) {
	stake := tierStake(tier)
	mustExactPayment(sent, stake)
	mustPlayer(user)
	if inQueue(user) {
		panic("already in queue")
	}
	if activeBattleFor(user) != nil {
		panic("already in a battle")
	}
	q := queueFor(tier)
	if len(*q) > 0 {
		foe := (*q)[0]
		*q = (*q)[1:]
		id, p := startPvPMatch(foe, user, tier, height)
		return id, p
	}
	*q = append(*q, user)
	return -1, nil
}

// LeaveQueue steps out of the queue. Returns the stake to refund;
// the tx wrapper sends it back.
func LeaveQueue(cur realm) {
	runtime.AssertOriginCall()
	amt, tier := leaveQueue(cur.Previous().Address())
	_ = tier
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	}
}

func leaveQueue(user address) (int64, int64) {
	for _, tier := range []int64{1, 5, 10} {
		q := queueFor(tier)
		for i, a := range *q {
			if a == user {
				*q = append((*q)[:i], (*q)[i+1:]...)
				return tierStake(tier), tier
			}
		}
	}
	panic("not in queue")
}

// startPvPMatch opens a PvP battle from one shared shuffled deck.
// Both fighters start at 100 HP with 52 SP. P1 acts first.
func startPvPMatch(p1, p2 address, tier int64, height int64) (int, []payout) {
	b := newBattle(p1, height)
	b.mode = "pvp"
	b.p2 = p2
	b.tier = tier
	b.pot = tierStake(tier) * 2
	b.p2HP = playerMaxHP
	b.p2MaxHP = playerMaxHP
	b.p1Skills = mustPlayer(p1).skills
	b.p2Skills = mustPlayer(p2).skills
	b.deadline = height + pvpTimeout
	// Reshuffle with both players in the seed, so neither side
	// alone picks the deck.
	b.deck = shuffleDeck(shuffleSeed(height, p1, b.id) + shuffleSeed(height, p2, b.id+1000))
	b.deckIdx = 0
	dealRound(b, height)
	mustPlayer(p1).battles++
	mustPlayer(p2).battles++
	return b.id, nil
}

// ClaimTimeout ends a stalled PvP battle after the 600 block
// window. The player who has not finished their round forfeits,
// the other player wins the pot. Anyone may call it.
func ClaimTimeout(cur realm, id int) {
	runtime.AssertOriginCall()
	p := claimTimeout(id, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func claimTimeout(id int, height int64) []payout {
	b := mustBattle(id)
	if b.mode != "pvp" {
		panic("not a pvp battle")
	}
	if b.status != "active" {
		panic("battle not active")
	}
	if height < b.deadline {
		panic("timeout has not passed yet")
	}
	if !b.p1Done {
		return finishBattle(b, b.p2, false)
	}
	if !b.p2Done {
		return finishBattle(b, b.p1, false)
	}
	panic("both sides are done, battle should have settled")
}

func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly the tier stake in ugnot")
	}
}

// Leaderboard returns players sorted by lifetime BJ XP, best first.
func Leaderboard() []*playerState {
	out := []*playerState{}
	for _, ps := range players {
		out = append(out, ps)
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].xp > out[i].xp {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	if len(out) > 10 {
		out = out[:10]
	}
	return out
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func cardsToString(cards []int) string {
	if len(cards) == 0 {
		return "none"
	}
	parts := []string{}
	for _, c := range cards {
		parts = append(parts, strconv.Itoa(c))
	}
	return strings.Join(parts, ",")
}

func winnerString(b *battle) string {
	if b.draw {
		return "draw"
	}
	if b.mode == "campaign" {
		if b.winner == b.p1 {
			return b.p1.String()
		}
		return "ai"
	}
	if b.winner == address("") {
		return "none"
	}
	return b.winner.String()
}

func battleLine(b *battle) string {
	p2 := "ai"
	if b.mode == "pvp" {
		p2 = b.p2.String()
	}
	turn := "done"
	if b.status == "active" {
		if b.mode == "campaign" {
			turn = b.p1.String()
		} else {
			turn = b.turn.String()
		}
	}
	return "BATTLE " + strconv.Itoa(b.id) + " " + b.mode + " " + b.status + " " +
		strconv.Itoa(b.round) + " " + b.p1.String() + " " + p2 + " " +
		strconv.Itoa(b.p1HP) + " " + strconv.Itoa(b.p2HP) + " " +
		strconv.Itoa(b.p1MaxHP) + " " + strconv.Itoa(b.p2MaxHP) + " " +
		cardsToString(b.p1Cards) + " " + cardsToString(b.p2Cards) + " " +
		strconv.Itoa(p1Total(b)) + " " + strconv.Itoa(p2Total(b)) + " " +
		strconv.Itoa(52-b.deckIdx) + " " + turn + " " +
		strconv.Itoa(b.p1SP) + " " + strconv.Itoa(b.p2SP) + " " +
		strconv.Itoa(boolToInt(b.p1Done)) + " " + strconv.Itoa(boolToInt(b.p2Done)) + " " +
		winnerString(b) + " " + strconv.Itoa(b.zone) + " " + strconv.Itoa(b.stage) + " " +
		strconv.Itoa(b.aiFighter)
}

// Render serves the read views. Player views take the address as a
// path suffix. "leaderboard", "pot", "queue", "zones" are global.
func Render(path string) string {
	if path == "leaderboard" {
		out := ""
		for _, p := range Leaderboard() {
			out += "LEADER " + p.user.String() + " " + strconv.Itoa(int(p.xp)) + " " + strconv.Itoa(p.level) + " " + strconv.Itoa(p.pvpWins) + "\n"
		}
		return out
	}
	if path == "pot" {
		return "POT " + strconv.FormatInt(milestonePot, 10) + "\n"
	}
	if path == "queue" {
		out := ""
		for _, tier := range []int64{1, 5, 10} {
			q := queueFor(tier)
			for _, a := range *q {
				out += "QUEUE " + strconv.FormatInt(tier, 10) + " " + a.String() + "\n"
			}
		}
		if out == "" {
			return "QUEUE empty\n"
		}
		return out
	}
	if path == "zones" {
		out := ""
		for z := 1; z <= zonesCount; z++ {
			out += "ZONE " + strconv.Itoa(z) + " " + zoneName(z) + " " + strconv.Itoa(stagesPerZone) + "\n"
		}
		return out
	}
	if path == "" {
		return "# BATTLE BLACKJACK\n\nTwo fighters, one shared deck, HP on the line. Each round is a blackjack hand: closest to 21 without busting deals damage, base 10 times the round number. First to drop the opponent HP to 0 wins the match, at most 10 rounds. Draw, play a skill, or hold on your turn. SP starts at 52 per match. Campaign: 6 zones, 9 stages each, clear a stage to unlock the next. PvP Quick Match stakes 1, 5 or 10 testnet GNOT, winner takes 90% of the pot, builder takes 10%, draw refunds both stakes. Milestones pay GNOT from the builder-seeded pot at levels 20, 50, 70, 90 and 100. Player summary: Render(\"<your address>\"). Battle: Render(\"battle/<id>\"). My battle: Render(\"mybattle/<your address>\"). Progress: Render(\"progress/<your address>\"). Skills: Render(\"skills/<your address>\"). Zones: Render(\"zones\"). Leaderboard: Render(\"leaderboard\").\n"
	}
	parts := strings.Split(path, "/")
	kind := parts[0]
	addrStr := ""
	if len(parts) > 1 {
		addrStr = parts[1]
	} else if kind != "fighters" && kind != "milestones" && kind != "battle" && kind != "mybattle" && kind != "progress" && kind != "skills" {
		addrStr = kind
		kind = ""
	}
	if kind == "" {
		return renderPlayer(address(addrStr))
	}
	if kind == "fighters" {
		ps := findPlayer(address(addrStr))
		out := ""
		for id := 1; id <= 11; id++ {
			d := fighterDefByID(id)
			unlocked := 0
			if ps != nil && ps.unlocked[id] {
				unlocked = 1
			}
			out += "FIGHTER " + strconv.Itoa(id) + " " + d.name + " " + d.rarity + " " + strconv.Itoa(unlocked) + "\n"
		}
		return out
	}
	if kind == "milestones" {
		ps := findPlayer(address(addrStr))
		out := "POT " + strconv.FormatInt(milestonePot, 10) + "\n"
		for _, lvl := range []int{20, 50, 70, 90, 100} {
			claimed := 0
			eligible := 0
			if ps != nil {
				if ps.claimed[lvl] {
					claimed = 1
				}
				if ps.level >= lvl {
					eligible = 1
				}
			}
			out += "MILESTONE " + strconv.Itoa(lvl) + " " + strconv.FormatInt(milestoneReward(lvl), 10) + " " + strconv.Itoa(claimed) + " " + strconv.Itoa(eligible) + "\n"
		}
		return out
	}
	if kind == "battle" {
		n, err := strconv.Atoi(addrStr)
		if err != nil {
			return "BATTLE none\n"
		}
		b := findBattle(n)
		if b == nil {
			return "BATTLE none\n"
		}
		return battleLine(b) + "\n"
	}
	if kind == "mybattle" {
		b := activeBattleFor(address(addrStr))
		if b == nil {
			return "BATTLE none\n"
		}
		return battleLine(b) + "\n"
	}
	if kind == "progress" {
		ps := findPlayer(address(addrStr))
		cleared := 0
		if ps != nil {
			cleared = ps.cleared
		}
		out := "PROGRESS " + strconv.Itoa(cleared) + "\n"
		for z := 1; z <= zonesCount; z++ {
			inZone := 0
			for s := 1; s <= stagesPerZone; s++ {
				if stageIndex(z, s) < cleared {
					inZone++
				}
			}
			out += "ZONEPROGRESS " + strconv.Itoa(z) + " " + zoneName(z) + " " + strconv.Itoa(inZone) + "\n"
		}
		return out
	}
	if kind == "skills" {
		ps := findPlayer(address(addrStr))
		s1, s2, s3 := 1, 2, 3
		if ps != nil {
			s1, s2, s3 = ps.skills[0], ps.skills[1], ps.skills[2]
		}
		out := "SKILLS " + strconv.Itoa(s1) + " " + strconv.Itoa(s2) + " " + strconv.Itoa(s3) + "\n"
		for id := 1; id <= 6; id++ {
			d := skillDefByID(id)
			out += "SKILLDEF " + strconv.Itoa(id) + " " + d.name + " " + strconv.Itoa(d.cost) + "\n"
		}
		return out
	}
	return ""
}

func renderPlayer(user address) string {
	ps := findPlayer(user)
	if ps == nil {
		return "PLAYER " + user.String() + "\nLEVEL 0\nXP 0\nFIGHTER 0\nBATTLES 0\nROUNDWINS 0\nMATCHWINS 0\nAIWINS 0\nPVPWINS 0\nPVPLOSSES 0\nPROGRESS 0\nSKILLS 1 2 3\n"
	}
	out := "PLAYER " + ps.user.String() + "\n"
	out += "LEVEL " + strconv.Itoa(ps.level) + "\n"
	out += "XP " + strconv.Itoa(int(ps.xp)) + "\n"
	out += "FIGHTER " + strconv.Itoa(ps.fighter) + "\n"
	out += "BATTLES " + strconv.Itoa(ps.battles) + "\n"
	out += "ROUNDWINS " + strconv.Itoa(ps.roundWins) + "\n"
	out += "MATCHWINS " + strconv.Itoa(ps.matchWins) + "\n"
	out += "AIWINS " + strconv.Itoa(ps.aiWins) + "\n"
	out += "PVPWINS " + strconv.Itoa(ps.pvpWins) + "\n"
	out += "PVPLOSSES " + strconv.Itoa(ps.pvpLosses) + "\n"
	out += "PROGRESS " + strconv.Itoa(ps.cleared) + "\n"
	out += "SKILLS " + strconv.Itoa(ps.skills[0]) + " " + strconv.Itoa(ps.skills[1]) + " " + strconv.Itoa(ps.skills[2]) + "\n"
	return out
}
