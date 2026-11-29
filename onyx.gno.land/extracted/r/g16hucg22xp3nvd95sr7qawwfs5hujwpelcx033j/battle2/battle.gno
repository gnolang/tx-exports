// BATTLE BLACKJACK 2. Same core as battle: two fighters, HP, one
// shared 52-card deck, max 10 rounds, damage 10 x round number,
// round winner closest to 21 without busting, tie rule, deck
// reshuffle, 6 skills, 52 SP per match, milestones L20 10 / L50 20 /
// L70 30 / L90 40 / L100 50 GNOT plus fighter 11 at 100, BJ level
// 20 XP per level, round win +10 XP, match win +40 XP, PvP loser
// +10 XP, 600-block match timeout, 90/10 fee split, tie refunds
// both in full with no fee.
//
// NEW IN battle2.
// CAMPAIGN: 5 named stages, 50 levels each, 250 levels total.
// Dungeon, Ember Caves, Frost Peaks, Storm Ridge, Shadow Vault.
// Beating level n unlocks n+1, beating level 50 unlocks the next
// stage. Level 50 of each stage is a BOSS. AI HP curve:
// normal level idx 0..249 is 50 + idx/2 (50 at Dungeon 1, 174 at
// Shadow Vault 50). Boss HP is 2.5x the normal level-50 HP of its
// stage: Dungeon 185, Ember Caves 247, Frost Peaks 310, Storm Ridge
// 372, Shadow Vault 435. Max damage in a match is 550 (win all 10
// rounds: 10+20+...+100) plus Quick Jab, so every boss is beatable
// by winning rounds, with skills and upgrades as the way through.
// AI stands on 17 in stage 1, 16 in stages 2-3, 15 in stages 4-5,
// and uses skills from stage 2 on.
// POWER: each campaign level costs 10 power. Every player gets a
// full refill to 100 power every 12 hours: 8640 blocks at 5 seconds
// per block. Refill is lazy: any power touch (start, explicit
// RefillPower) sets power to 100 when at least 8640 blocks passed
// since the last refill. Power also comes from Race Pass rewards
// and the shop (chips only, never GNOT).
// TIMER: 15 seconds per turn in the UI. The realm backstop is 10
// blocks (about 50 seconds at 5s per block): ClaimTurnForfeit only
// works after 10 blocks with no action, so a tx that takes a few
// blocks to confirm never unfairly forfeits a player who acted in
// time. It auto-holds the stalled side and passes the turn. The
// 600-block match timeout is unchanged.
// STARTERS: 5 free starters, identical attributes (100 base HP),
// no skill: Daichi Mori 1, Yuna Hayate 2, Takeshi Goro 3, Sakura
// Hana 4, Kenta Rai 5. Mika 6 unlocks at 5, Haruto/Aiko/Shin 7-9
// at 10, Sora 10 at 20, Renji 11 at 100.
// UPGRADES: UpgradeFighter, chips only, +50 max HP per level,
// cap 10 levels, chip cost 100 x (level+1): 100, 200, ..., 1000,
// 5500 chips total. At upgrade level 3 the fighter unlocks the
// SHIELD passive: when HP drops below 30% of max, the next incoming
// damage is halved, once per match.
// SKILL UPGRADES: each of the 6 skills levels 0 to 5. Upgrade to
// level L costs L fragments plus (L+1) GNOT: L1 1 frag + 2 GNOT,
// L2 2 frag + 3 GNOT, L3 3 frag + 4 GNOT, L4 4 frag + 5 GNOT,
// L5 5 frag + 6 GNOT. Fragments cost 1 GNOT each via BuyFragment.
// Effects: Power Surge +3 +1 per level (3..8). Heavy Draw forces a
// draw plus 2 damage per level (0..10). Iron Guard cuts damage by
// 50% + 5% per level (50..75%). Second Wind heals 2 HP per level
// (0..10) on use. Quick Jab deals 5 + 2 per level (5..15).
// Adrenaline heals 10 + 3 per level (10..25).
// RACE PASS: free track only, 20 levels, 100 race XP per level
// (race XP is the same XP earned from campaign and PvP matches).
// Rewards: L1 50 chips, L2 100 chips, L3 1 frag, L4 50 chips,
// L5 +10 power, L6 100 chips, L7 2 frag, L8 50 chips, L9 100 chips,
// L10 +10 power, L11 150 chips, L12 2 frag, L13 100 chips,
// L14 150 chips, L15 +10 power, L16 3 frag, L17 150 chips,
// L18 200 chips, L19 3 frag, L20 500 chips + 5 frag + full power.
// MAILBOX: per-player inbox, cap 50, newest first in the render.
// SHOP: fragments 1 GNOT each (same BuyFragment path), full power
// refill 200 chips, never GNOT. No other GNOT purchases.
// PVP: fixed stake 10 GNOT, one queue, FIFO instant match. Winner
// gets 18 GNOT, builder gets 2 GNOT in the same settling tx.
// CHIPS: campaign match win +50, PvP match win +100, plus Race
// Pass rewards. Chips buy upgrades and power refills only.
// Randomness is demo-grade, as before. Testnet only, no real money.
//
// Caller identity: every tx function reads the caller from
// cur.Previous().Address(), never from a frontend-supplied address.
// Payments are verified with unsafe.OriginSend() paired with
// cur.Previous().IsUserCall(), per the stdlib security guidance.
package battle2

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
	stagesCount    = 5
	levelsPerStage = 50
	totalStages  = 250
	powerMax     = 100
	powerCost    = 10
	powerRefillBlocks = 8640 // 12 hours at 5 seconds per block
	turnTimeoutBlocks = 10   // realm backstop for the 15s UI timer
	pvpStakeUgnot = 10_000_000
	upgradeHPPerLevel = 50
	upgradeMaxLevel   = 10
	shieldUnlockLevel = 3
	skillMaxLevel     = 5
	fragmentPriceUgnot = 1_000_000
	raceXPPerLevel  = 100
	raceMaxLevel    = 20
	shopPowerRefillChips = 200
	chipsCampaignWin = 50
	chipsPvpWin      = 100
)

var builderAddr = address(builderAddrStr)

var milestonePot int64 // ugnot seeded by the builder, pays milestones only

type mailMsg struct {
	height int64
	text   string
}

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
	cleared    int // campaign levels cleared, 0..250; level idx is open when idx <= cleared
	chips      int64
	fragments  int
	power      int
	lastRefill int64 // block height of the last power refill
	upgrades   map[int]int // fighter id -> upgrade level 0..10
	skillLvls  map[int]int // skill id -> level 0..5
	raceClaimed map[int]bool // race pass level -> claimed
	raceXP     int64 // XP earned from campaign + PvP matches, drives the race pass
	campXP     int64
	pvpXP      int64
	mailbox    []mailMsg // oldest first in storage, newest first in the render
}

func addMail(ps *playerState, height int64, text string) {
	ps.mailbox = append(ps.mailbox, mailMsg{height, text})
	if len(ps.mailbox) > 50 {
		ps.mailbox = ps.mailbox[len(ps.mailbox)-50:]
	}
}

func maxHPFor(ps *playerState) int {
	return playerMaxHP + upgradeHPPerLevel*ps.upgrades[ps.fighter]
}

func refillPower(ps *playerState, height int64) {
	if ps.lastRefill == 0 {
		ps.lastRefill = height
		return
	}
	if height-ps.lastRefill >= powerRefillBlocks {
		ps.power = powerMax
		ps.lastRefill = height
	}
}

var players = map[string]*playerState{}

// fighterDef is the static table of the 11 fighters. Starters 1-5
// are free at register, all identical (100 base HP, no skill).
// Mika 6 unlocks at level 5, Epics 7-9 at 10, Legendary 10 at 20.
// Fighter 11 unlocks only at level 100, through the level 100
// milestone claim.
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
	case id >= 1 && id <= 5:
		return 1
	case id == 6:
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
	ps.raceXP += amount
	ps.level = levelFor(ps.xp)
}

// Register picks 1 of the 5 free starters. All five have identical
// attributes (100 base HP, no skill); the pick is cosmetic.
func Register(cur realm, starterID int) {
	runtime.AssertOriginCall()
	register(cur.Previous().Address(), starterID, runtime.ChainHeight())
}

func register(user address, starterID int, height int64) {
	if starterID < 1 || starterID > 5 {
		panic("pick a starter fighter (1-5)")
	}
	if findPlayer(user) != nil {
		panic("already registered")
	}
	ps := &playerState{
		user:        user,
		level:       1,
		fighter:     starterID,
		unlocked:    map[int]bool{1: true, 2: true, 3: true, 4: true, 5: true},
		claimed:     map[int]bool{},
		skills:      [3]int{1, 2, 3},
		power:       powerMax,
		lastRefill:  height,
		upgrades:    map[int]int{},
		skillLvls:   map[int]int{},
		raceClaimed: map[int]bool{},
	}
	addMail(ps, height, "Welcome to Tap Dojo. Your starter is ready, power is full at 100.")
	players[user.String()] = ps
}

// RefillPower applies the 12-hour power refill on chain. Free, no
// cost: it only moves power to 100 when 8640 blocks passed since
// the last refill.
func RefillPower(cur realm) {
	runtime.AssertOriginCall()
	refillPower(mustPlayer(cur.Previous().Address()), runtime.ChainHeight())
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
	addMail(ps, 0, "Milestone level "+strconv.Itoa(level)+" claimed.")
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

// Skill level effects. Level 0 is the base effect.
func surgeBonus(lvl int) int { return 3 + lvl }
func heavyDrawDmg(lvl int) int { return 2 * lvl }
func guardCutPct(lvl int) int { return 50 + 5*lvl }
func secondWindHeal(lvl int) int { return 2 * lvl }
func quickJabDmg(lvl int) int { return 5 + 2*lvl }
func adrenalineHeal(lvl int) int { return 10 + 3*lvl }

// skillUpgradeGnotCost is the GNOT (ugnot) paid to reach target
// level L: L1 2, L2 3, L3 4, L4 5, L5 6 GNOT.
func skillUpgradeGnotCost(target int) int64 { return int64(target+1) * 1_000_000 }
// skillUpgradeFragCost is the fragments consumed to reach target
// level L: L1 1, L2 2, L3 3, L4 4, L5 5 fragments.
func skillUpgradeFragCost(target int) int { return target }

func skillLvlOf(ps *playerState, id int) int { return ps.skillLvls[id] }

// BuyFragment buys fragments at 1 GNOT each, exact payment.
func BuyFragment(cur realm, count int) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	buyFragment(cur.Previous().Address(), count, unsafe.OriginSend())
}

func buyFragment(user address, count int, sent chain.Coins) {
	if count < 1 || count > 100 {
		panic("buy 1 to 100 fragments at a time")
	}
	want := int64(count) * fragmentPriceUgnot
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly 1 GNOT per fragment")
	}
	ps := mustPlayer(user)
	ps.fragments += count
}

// UpgradeSkill levels one skill up, paying GNOT plus fragments.
func UpgradeSkill(cur realm, skillID int) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	upgradeSkill(cur.Previous().Address(), skillID, unsafe.OriginSend())
}

func upgradeSkill(user address, skillID int, sent chain.Coins) {
	if skillID < 1 || skillID > 6 {
		panic("skill must be 1 to 6")
	}
	ps := mustPlayer(user)
	lvl := ps.skillLvls[skillID]
	if lvl >= skillMaxLevel {
		panic("skill is already max level")
	}
	target := lvl + 1
	want := skillUpgradeGnotCost(target)
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly the skill upgrade price in GNOT")
	}
	if ps.fragments < skillUpgradeFragCost(target) {
		panic("not enough fragments for this skill upgrade")
	}
	ps.fragments -= skillUpgradeFragCost(target)
	ps.skillLvls[skillID] = target
}

// UpgradeFighter raises a fighter's upgrade level, chips only:
// +50 max HP per level, cap 10, chip cost 100 x (level+1).
func UpgradeFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	upgradeFighter(cur.Previous().Address(), id)
}

func upgradeCost(level int) int64 { return int64(100 * (level + 1)) }

func upgradeFighter(user address, id int) {
	if id < 1 || id > 11 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if !ps.unlocked[id] {
		panic("fighter not unlocked yet")
	}
	lvl := ps.upgrades[id]
	if lvl >= upgradeMaxLevel {
		panic("fighter is already max upgrade level")
	}
	cost := upgradeCost(lvl)
	if ps.chips < cost {
		panic("not enough chips for this upgrade")
	}
	ps.chips -= cost
	ps.upgrades[id] = lvl + 1
}

// BuyPowerRefill is the shop power refill: full refill to 100
// power for 200 chips, never GNOT.
func BuyPowerRefill(cur realm) {
	runtime.AssertOriginCall()
	buyPowerRefill(cur.Previous().Address(), runtime.ChainHeight())
}

func buyPowerRefill(user address, height int64) {
	ps := mustPlayer(user)
	refillPower(ps, height)
	if ps.power >= powerMax {
		panic("power is already full")
	}
	if ps.chips < shopPowerRefillChips {
		panic("not enough chips for a power refill")
	}
	ps.chips -= shopPowerRefillChips
	ps.power = powerMax
	ps.lastRefill = height
}

// Race pass rewards. Returns chips, fragments, power.
func raceReward(level int) (int64, int, int) {
	switch level {
	case 1:
		return 50, 0, 0
	case 2:
		return 100, 0, 0
	case 3:
		return 0, 1, 0
	case 4:
		return 50, 0, 0
	case 5:
		return 0, 0, 10
	case 6:
		return 100, 0, 0
	case 7:
		return 0, 2, 0
	case 8:
		return 50, 0, 0
	case 9:
		return 100, 0, 0
	case 10:
		return 0, 0, 10
	case 11:
		return 150, 0, 0
	case 12:
		return 0, 2, 0
	case 13:
		return 100, 0, 0
	case 14:
		return 150, 0, 0
	case 15:
		return 0, 0, 10
	case 16:
		return 0, 3, 0
	case 17:
		return 150, 0, 0
	case 18:
		return 200, 0, 0
	case 19:
		return 0, 3, 0
	case 20:
		return 500, 5, 100
	}
	panic("no race pass level")
}

func raceLevelFor(raceXP int64) int {
	l := int(raceXP/int64(raceXPPerLevel)) + 1
	if l > raceMaxLevel {
		l = raceMaxLevel
	}
	return l
}

// ClaimRacePass claims one free-track race pass level, one time.
// The player needs level x 100 race XP.
func ClaimRacePass(cur realm, level int) {
	runtime.AssertOriginCall()
	claimRacePass(cur.Previous().Address(), level, runtime.ChainHeight())
}

func claimRacePass(user address, level int, height int64) {
	if level < 1 || level > raceMaxLevel {
		panic("race pass level must be 1 to 20")
	}
	ps := mustPlayer(user)
	if ps.raceXP < int64(level*raceXPPerLevel) {
		panic("not enough race XP for this race pass level")
	}
	if ps.raceClaimed[level] {
		panic("race pass level already claimed")
	}
	ps.raceClaimed[level] = true
	chips, frags, power := raceReward(level)
	ps.chips += chips
	ps.fragments += frags
	ps.power += power
	if ps.power > powerMax {
		ps.power = powerMax
	}
	addMail(ps, height, "Race Pass level "+strconv.Itoa(level)+" claimed.")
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

// ---- Campaign ----

func stageName(stage int) string {
	switch stage {
	case 1:
		return "Dungeon"
	case 2:
		return "Ember Caves"
	case 3:
		return "Frost Peaks"
	case 4:
		return "Storm Ridge"
	case 5:
		return "Shadow Vault"
	}
	panic("stage must be 1 to 5")
}

// levelIndex numbers campaign levels 0 to 249 across the map.
func levelIndex(stage int, level int) int {
	if stage < 1 || stage > stagesCount {
		panic("stage must be 1 to 5")
	}
	if level < 1 || level > levelsPerStage {
		panic("level must be 1 to 50")
	}
	return (stage-1)*levelsPerStage + (level - 1)
}

func stageOf(idx int) int {
	return idx/levelsPerStage + 1
}

func levelOf(idx int) int {
	return idx%levelsPerStage + 1
}

func isBossLevel(level int) bool { return level == levelsPerStage }

// aiMaxHP grows slowly with the level: 50 at Dungeon 1, 174 at
// Shadow Vault 50. Formula: 50 + idx/2.
func aiMaxHP(idx int) int {
	return 50 + idx/2
}

// bossHP is 2.5x the normal level-50 HP of the stage:
// Dungeon 185, Ember Caves 247, Frost Peaks 310, Storm Ridge 372,
// Shadow Vault 435. Every boss is beatable: winning all 10 rounds
// deals 550 damage, plus Quick Jab on top.
func bossHP(stage int) int {
	normal := aiMaxHP(levelIndex(stage, levelsPerStage))
	return normal * 5 / 2
}

func aiHPFor(stage int, level int) int {
	if isBossLevel(level) {
		return bossHP(stage)
	}
	return aiMaxHP(levelIndex(stage, level))
}

// aiStandAt is the total the AI stands on: 17 in stage 1, 16 in
// stages 2 and 3, 15 in stages 4 and 5.
func aiStandAt(idx int) int {
	if idx < 50 {
		return 17
	}
	if idx < 150 {
		return 16
	}
	return 15
}

// aiUsesSkills from stage 2 onward.
func aiUsesSkills(idx int) bool {
	return idx >= 50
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
	lastAction int64 // block height of the last action in this match
	p1ShieldUsed bool // shield passive used this match
	p2ShieldUsed bool
	p1SkillLvls [6]int // skill levels snapshot at match start
	p2SkillLvls [6]int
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

func skillLvlsSnapshot(ps *playerState) [6]int {
	var out [6]int
	for i := 1; i <= 6; i++ {
		out[i-1] = ps.skillLvls[i]
	}
	return out
}

func newBattle(p1 address, height int64, p1MaxHP int) *battle {
	id := nextBattle
	nextBattle++
	b := &battle{
		id:         id,
		status:     "active",
		round:      1,
		p1:         p1,
		p1HP:       p1MaxHP,
		p1MaxHP:    p1MaxHP,
		p1SP:       startSP,
		p2SP:       startSP,
		turn:       p1,
		lastAction: height,
		deck:       shuffleDeck(shuffleSeed(height, p1, id)),
	}
	battles[strconv.Itoa(id)] = b
	return b
}

func upgradeLvlForBattle(b *battle, isP1 bool) int {
	var ps *playerState
	if isP1 {
		ps = findPlayer(b.p1)
	} else if b.mode == "pvp" {
		ps = findPlayer(b.p2)
	} else {
		return 0
	}
	if ps == nil {
		return 0
	}
	return ps.upgrades[ps.fighter]
}

// skillLvlInBattle returns the levelled effect level for a skill
// in this battle, for the given side.
func skillLvlInBattle(b *battle, isP1 bool, skillID int) int {
	if isP1 {
		return b.p1SkillLvls[skillID-1]
	}
	return b.p2SkillLvls[skillID-1]
}

// applyShieldPassive halves incoming damage once per match when
// the defender's HP is below 30% of max and the defender's
// fighter is upgrade level 3 or higher. Returns final damage
// and whether the shield was consumed.
func applyShieldPassive(b *battle, targetIsP1 bool, dmg int, upgradeLvl int) (int, bool) {
	if upgradeLvl < shieldUnlockLevel {
		return dmg, false
	}
	used := b.p1ShieldUsed
	hp := b.p1HP
	maxHP := b.p1MaxHP
	if !targetIsP1 {
		used = b.p2ShieldUsed
		hp = b.p2HP
		maxHP = b.p2MaxHP
	}
	if used {
		return dmg, false
	}
	if hp*100 >= maxHP*30 {
		return dmg, false
	}
	dmg = dmg / 2
	if dmg < 1 {
		dmg = 1
	}
	return dmg, true
}

func markShieldUsed(b *battle, targetIsP1 bool) {
	if targetIsP1 {
		b.p1ShieldUsed = true
	} else {
		b.p2ShieldUsed = true
	}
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

// StartCampaignBattle opens a campaign battle on one level. The
// level must be unlocked: level index 0 is always open, any later
// level needs the previous level cleared. Costs 10 power; the
// 12-hour refill is applied first. Returns the battle id.
func StartCampaignBattle(cur realm, stage int, level int) {
	runtime.AssertOriginCall()
	startCampaignBattle(cur.Previous().Address(), stage, level, runtime.ChainHeight())
}

func startCampaignBattle(user address, stage int, level int, height int64) int {
	ps := mustPlayer(user)
	if activeBattleFor(user) != nil {
		panic("finish your current battle first")
	}
	idx := levelIndex(stage, level)
	if idx > ps.cleared {
		panic("level is locked, clear the previous level first")
	}
	refillPower(ps, height)
	if ps.power < powerCost {
		panic("not enough power, wait for the 12 hour refill or buy a refill in the shop")
	}
	ps.power -= powerCost
	b := newBattle(user, height, maxHPFor(ps))
	b.mode = "campaign"
	b.zone = stage
	b.stage = level
	b.aiFighter = aiFighter(idx)
	b.p2HP = aiHPFor(stage, level)
	b.p2MaxHP = aiHPFor(stage, level)
	b.p1Skills = ps.skills
	b.p2Skills = ps.skills
	b.p1SkillLvls = skillLvlsSnapshot(ps)
	b.p2SkillLvls = skillLvlsSnapshot(ps)
	dealRound(b, height)
	ps.battles++
	return b.id
}

// aiPlayAndResolve plays the AI turn, then resolves the round. The
// AI draws until its stand threshold. On stages 19 and up it uses
// Power Surge once per round when its total is 13 or less.
func aiPlayAndResolve(b *battle, height int64) []payout {
	idx := levelIndex(b.zone, b.stage)
	standAt := aiStandAt(idx)
	for p2Total(b) < standAt {
		if aiUsesSkills(idx) && !b.p2Surge && p2Total(b) <= 13 && b.p2SP >= skillCost(1) {
			b.p2Bonus += surgeBonus(b.p2SkillLvls[0])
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
			dmg = dmg * (100 - guardCutPct(b.p2SkillLvls[2])) / 100
			if dmg < 1 {
				dmg = 1
			}
		}
		var consumed bool
		dmg, consumed = applyShieldPassive(b, false, dmg, upgradeLvlForBattle(b, false))
		if consumed {
			markShieldUsed(b, false)
		}
		b.p2HP -= dmg
		awardRoundWin(b, b.p1)
	} else if w == 2 {
		dmg := baseDamage * b.round
		if b.p1Shield {
			dmg = dmg * (100 - guardCutPct(b.p1SkillLvls[2])) / 100
			if dmg < 1 {
				dmg = 1
			}
		}
		var consumed bool
		dmg, consumed = applyShieldPassive(b, true, dmg, upgradeLvlForBattle(b, true))
		if consumed {
			markShieldUsed(b, true)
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
			ps.campXP += xpRoundWin
			addXP(ps, xpRoundWin)
		}
		return
	}
	ps := mustPlayer(who)
	ps.roundWins++
	ps.pvpXP += xpRoundWin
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
			ps.campXP += xpDraw
			addXP(ps, xpDraw)
			return nil
		}
		if winner == b.p1 {
			ps.matchWins++
			ps.aiWins++
			ps.campXP += xpMatchWin
			ps.chips += chipsCampaignWin
			addXP(ps, xpMatchWin)
			idx := levelIndex(b.zone, b.stage)
			if idx == ps.cleared && ps.cleared < totalStages {
				ps.cleared++
				if b.stage == levelsPerStage {
					addMail(ps, 0, "Cleared "+stageName(b.zone)+". The next stage is open.")
				}
			}
		}
		return nil
	}
	if draw {
		mustPlayer(b.p1).pvpXP += xpDraw
		mustPlayer(b.p2).pvpXP += xpDraw
		addXP(mustPlayer(b.p1), xpDraw)
		addXP(mustPlayer(b.p2), xpDraw)
		addMail(mustPlayer(b.p1), 0, "PvP match ended in a draw. Stake refunded in full.")
		addMail(mustPlayer(b.p2), 0, "PvP match ended in a draw. Stake refunded in full.")
		return []payout{{b.p1, pvpStakeUgnot}, {b.p2, pvpStakeUgnot}}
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
	wps.pvpXP += xpMatchWin
	wps.chips += chipsPvpWin
	lps.pvpLosses++
	lps.pvpXP += xpPvpLoss
	addXP(wps, xpMatchWin)
	addXP(lps, xpPvpLoss)
	addMail(wps, 0, "PvP match won. You take 18 GNOT.")
	addMail(lps, 0, "PvP match lost. Your 10 GNOT stake is gone.")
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
	b.lastAction = height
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
	b.lastAction = height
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
	case 1: // Power Surge: +3 +1 per skill level to your hand total this round.
		if isP1 {
			b.p1Bonus += surgeBonus(skillLvlInBattle(b, true, 1))
			b.p1Surge = true
		} else {
			b.p2Bonus += surgeBonus(skillLvlInBattle(b, false, 1))
			b.p2Surge = true
		}
	case 2: // Heavy Draw: opponent draws a card now, plus 2 damage per skill level.
		var p []payout
		if isP1 {
			p = heavyDraw(b, false, height)
			dmg := heavyDrawDmg(skillLvlInBattle(b, true, 2))
			if dmg > 0 {
				var consumed bool
				dmg, consumed = applyShieldPassive(b, false, dmg, upgradeLvlForBattle(b, false))
				if consumed {
					markShieldUsed(b, false)
				}
				b.p2HP -= dmg
				if b.p2HP <= 0 {
					return finishBattle(b, b.p1, false)
				}
			}
		} else {
			p = heavyDraw(b, true, height)
			dmg := heavyDrawDmg(skillLvlInBattle(b, false, 2))
			if dmg > 0 {
				var consumed bool
				dmg, consumed = applyShieldPassive(b, true, dmg, upgradeLvlForBattle(b, true))
				if consumed {
					markShieldUsed(b, true)
				}
				b.p1HP -= dmg
				if b.p1HP <= 0 {
					if b.mode == "campaign" {
						return finishBattle(b, address(""), false)
					}
					return finishBattle(b, b.p2, false)
				}
			}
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
	case 4: // Second Wind: discard your lowest card, draw a new one, heal 2 HP per skill level.
		if isP1 {
			if len(b.p1Cards) < 1 {
				panic("no card to discard")
			}
			b.p1Cards = discardLowest(b.p1Cards)
			b.p1Cards = append(b.p1Cards, drawFromDeck(b, height))
			b.p1HP += secondWindHeal(skillLvlInBattle(b, true, 4))
			if b.p1HP > b.p1MaxHP {
				b.p1HP = b.p1MaxHP
			}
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
			b.p2HP += secondWindHeal(skillLvlInBattle(b, false, 4))
			if b.p2HP > b.p2MaxHP {
				b.p2HP = b.p2MaxHP
			}
			if p2Total(b) > 21 || p2Total(b) == 21 {
				b.p2Done = true
				return advanceAfterDone(b, user, height)
			}
		}
	case 5: // Quick Jab: 5 + 2 per skill level damage to the opponent HP now.
		if isP1 {
			dmg := quickJabDmg(skillLvlInBattle(b, true, 5))
			var consumed bool
			dmg, consumed = applyShieldPassive(b, false, dmg, upgradeLvlForBattle(b, false))
			if consumed {
				markShieldUsed(b, false)
			}
			b.p2HP -= dmg
			if b.p2HP <= 0 {
				return finishBattle(b, b.p1, false)
			}
		} else {
			dmg := quickJabDmg(skillLvlInBattle(b, false, 5))
			var consumed bool
			dmg, consumed = applyShieldPassive(b, true, dmg, upgradeLvlForBattle(b, true))
			if consumed {
				markShieldUsed(b, true)
			}
			b.p1HP -= dmg
			if b.p1HP <= 0 {
				if b.mode == "campaign" {
					return finishBattle(b, address(""), false)
				}
				return finishBattle(b, b.p2, false)
			}
		}
	case 6: // Adrenaline: restore 10 + 3 per skill level of your own HP now.
		if isP1 {
			b.p1HP += adrenalineHeal(skillLvlInBattle(b, true, 6))
			if b.p1HP > b.p1MaxHP {
				b.p1HP = b.p1MaxHP
			}
		} else {
			b.p2HP += adrenalineHeal(skillLvlInBattle(b, false, 6))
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
	b.lastAction = height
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

var queue []address

func inQueue(user address) bool {
	for _, q := range queue {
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

// JoinQueue joins the Quick Match queue, staking exactly 10 GNOT,
// sent with the call. When a second player joins, the two are
// matched at once and the battle starts. Returns the battle id
// when matched, -1 while waiting.
func JoinQueue(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	_, p := joinQueue(cur.Previous().Address(), unsafe.OriginSend(), runtime.ChainHeight())
	sendPayouts(cur, p)
}

func joinQueue(user address, sent chain.Coins, height int64) (int, []payout) {
	mustExactPayment(sent, pvpStakeUgnot)
	mustPlayer(user)
	if inQueue(user) {
		panic("already in queue")
	}
	if activeBattleFor(user) != nil {
		panic("already in a battle")
	}
	if len(queue) > 0 {
		foe := queue[0]
		queue = queue[1:]
		id, p := startPvPMatch(foe, user, height)
		return id, p
	}
	queue = append(queue, user)
	return -1, nil
}

// LeaveQueue steps out of the queue. Returns the stake to refund;
// the tx wrapper sends it back.
func LeaveQueue(cur realm) {
	runtime.AssertOriginCall()
	amt := leaveQueue(cur.Previous().Address())
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	}
}

func leaveQueue(user address) int64 {
	for i, a := range queue {
		if a == user {
			queue = append(queue[:i], queue[i+1:]...)
			return pvpStakeUgnot
		}
	}
	panic("not in queue")
}

// startPvPMatch opens a PvP battle from one shared shuffled deck.
// Both fighters start at their upgraded max HP with 52 SP. P1
// acts first.
func startPvPMatch(p1, p2 address, height int64) (int, []payout) {
	b := newBattle(p1, height, maxHPFor(mustPlayer(p1)))
	b.mode = "pvp"
	b.p2 = p2
	b.tier = 10
	b.pot = pvpStakeUgnot * 2
	b.p2HP = maxHPFor(mustPlayer(p2))
	b.p2MaxHP = maxHPFor(mustPlayer(p2))
	b.p1Skills = mustPlayer(p1).skills
	b.p2Skills = mustPlayer(p2).skills
	b.p1SkillLvls = skillLvlsSnapshot(mustPlayer(p1))
	b.p2SkillLvls = skillLvlsSnapshot(mustPlayer(p2))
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

// ClaimTurnForfeit is the realm backstop for the 15 second UI
// timer. Only after 10 blocks with no action (about 50 seconds
// at 5 seconds per block, far more than a tx needs to confirm)
// may the opponent claim it. The stalled side auto-holds and the
// turn passes; if both sides are done the round settles. It never
// ends the whole match on its own.
func ClaimTurnForfeit(cur realm, id int) {
	runtime.AssertOriginCall()
	p := claimTurnForfeit(id, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func claimTurnForfeit(id int, height int64) []payout {
	b := mustBattle(id)
	if b.mode != "pvp" {
		panic("not a pvp battle")
	}
	if b.status != "active" {
		panic("battle not active")
	}
	if height < b.lastAction+turnTimeoutBlocks {
		panic("turn timer has not run out yet, give them a little more time")
	}
	stalled := b.turn
	if stalled == b.p1 {
		if b.p1Done {
			panic("it is not their turn to stall")
		}
		b.p1Done = true
	} else {
		if b.p2Done {
			panic("it is not their turn to stall")
		}
		b.p2Done = true
	}
	b.lastAction = height
	if b.p1Done && b.p2Done {
		return resolveRound(b, height)
	}
	if stalled == b.p1 {
		b.turn = b.p2
	} else {
		b.turn = b.p1
	}
	return nil
}

func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly the stake in ugnot")
	}
}

// Leaderboard returns the campaign board: campaign XP first,
// then highest stage and level cleared, then total XP.
func Leaderboard() []*playerState {
	out := []*playerState{}
	for _, ps := range players {
		out = append(out, ps)
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].campXP > out[i].campXP ||
				(out[j].campXP == out[i].campXP && out[j].cleared > out[i].cleared) ||
				(out[j].campXP == out[i].campXP && out[j].cleared == out[i].cleared && out[j].xp > out[i].xp) {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	if len(out) > 10 {
		out = out[:10]
	}
	return out
}

// LeaderboardPvP returns the PvP board: PvP wins first, then PvP XP.
func LeaderboardPvP() []*playerState {
	out := []*playerState{}
	for _, ps := range players {
		out = append(out, ps)
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].pvpWins > out[i].pvpWins ||
				(out[j].pvpWins == out[i].pvpWins && out[j].pvpXP > out[i].pvpXP) {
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
		strconv.Itoa(b.aiFighter) + " " + strconv.FormatInt(b.tier, 10) + " " +
		strconv.FormatInt(b.pot, 10) + " " + strconv.FormatInt(b.lastAction, 10)
}

// Render serves the read views. Player views take the address as a
// path suffix. "leaderboard", "pot", "queue", "zones" are global.
func Render(path string) string {
	if path == "leaderboard" {
		out := ""
		for _, p := range Leaderboard() {
			out += "LEADER " + p.user.String() + " " + strconv.Itoa(int(p.campXP)) + " " + strconv.Itoa(p.level) + " " + strconv.Itoa(p.pvpWins) + " " + strconv.Itoa(p.cleared) + "\n"
		}
		return out
	}
	if path == "leaderboard/pvp" {
		out := ""
		for _, p := range LeaderboardPvP() {
			out += "LEADER " + p.user.String() + " " + strconv.Itoa(int(p.pvpXP)) + " " + strconv.Itoa(p.level) + " " + strconv.Itoa(p.pvpWins) + " " + strconv.Itoa(p.cleared) + "\n"
		}
		return out
	}
	if path == "pot" {
		return "POT " + strconv.FormatInt(milestonePot, 10) + "\n"
	}
	if path == "queue" {
		out := ""
		for _, a := range queue {
			out += "QUEUE 10 " + a.String() + "\n"
		}
		if out == "" {
			return "QUEUE empty\n"
		}
		return out
	}
	if path == "stages" {
		out := ""
		for st := 1; st <= stagesCount; st++ {
			out += "STAGE " + strconv.Itoa(st) + " " + stageName(st) + " " + strconv.Itoa(levelsPerStage) + " " + strconv.Itoa(bossHP(st)) + "\n"
		}
		return out
	}
	if path == "" {
		return "# BATTLE BLACKJACK 2\n\nTwo fighters, one shared deck, HP on the line. Each round is a blackjack hand: closest to 21 without busting deals damage, base 10 times the round number. First to drop the opponent HP to 0 wins the match, at most 10 rounds. Draw, play a skill, or hold on your turn, 15 seconds per turn in the UI. SP starts at 52 per match. Campaign: 5 stages, 50 levels each, clear a level to unlock the next, level 50 of each stage is a boss. Each level costs 10 power, power refills to 100 every 12 hours (8640 blocks). PvP Quick Match is a fixed 10 testnet GNOT stake, winner takes 18 GNOT, builder takes 2, draw refunds both stakes. Milestones pay GNOT from the builder-seeded pot at levels 20, 50, 70, 90 and 100. Player summary: Render(\"<your address>\"). Battle: Render(\"battle/<id>\"). My battle: Render(\"mybattle/<your address>\"). Progress: Render(\"progress/<your address>\"). Skills: Render(\"skills/<your address>\"). Stages: Render(\"stages\"). Leaderboard: Render(\"leaderboard\"), PvP: Render(\"leaderboard/pvp\"). Mailbox: Render(\"mailbox/<your address>\"). Race Pass: Render(\"racepass/<your address>\").\n"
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
		for st := 1; st <= stagesCount; st++ {
			inStage := 0
			for lv := 1; lv <= levelsPerStage; lv++ {
				if levelIndex(st, lv) < cleared {
					inStage++
				}
			}
			out += "STAGEPROGRESS " + strconv.Itoa(st) + " " + stageName(st) + " " + strconv.Itoa(inStage) + "\n"
		}
		return out
	}
	if kind == "mailbox" {
		ps := findPlayer(address(addrStr))
		if ps == nil {
			return "MAILBOX 0\n"
		}
		out := "MAILBOX " + strconv.Itoa(len(ps.mailbox)) + "\n"
		for i := len(ps.mailbox) - 1; i >= 0; i-- {
			m := ps.mailbox[i]
			out += "MAIL " + strconv.FormatInt(m.height, 10) + " " + m.text + "\n"
		}
		return out
	}
	if kind == "racepass" {
		ps := findPlayer(address(addrStr))
		if ps == nil {
			return "RACEPASS 0 1\n"
		}
		out := "RACEPASS " + strconv.FormatInt(ps.raceXP, 10) + " " + strconv.Itoa(raceLevelFor(ps.raceXP)) + "\n"
		for lv := 1; lv <= raceMaxLevel; lv++ {
			claimed := 0
			if ps.raceClaimed[lv] {
				claimed = 1
			}
			chips, frags, power := raceReward(lv)
			out += "RACELEVEL " + strconv.Itoa(lv) + " " + strconv.FormatInt(chips, 10) + " " + strconv.Itoa(frags) + " " + strconv.Itoa(power) + " " + strconv.Itoa(claimed) + "\n"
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
			lvl := 0
			if ps != nil {
				lvl = ps.skillLvls[id]
			}
			out += "SKILLDEF " + strconv.Itoa(id) + " " + d.name + " " + strconv.Itoa(d.cost) + " " + strconv.Itoa(lvl) + "\n"
		}
		return out
	}
	return ""
}

func renderPlayer(user address) string {
	ps := findPlayer(user)
	if ps == nil {
		return "PLAYER " + user.String() + "\nLEVEL 0\nXP 0\nFIGHTER 0\nBATTLES 0\nROUNDWINS 0\nMATCHWINS 0\nAIWINS 0\nPVPWINS 0\nPVPLOSSES 0\nPROGRESS 0\nSKILLS 1 2 3\nCHIPS 0\nFRAGMENTS 0\nPOWER 0\nRACE 0\nCAMPXP 0\nPVPXP 0\nMAXHP 100\nMAILCOUNT 0\n"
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
	out += "CHIPS " + strconv.FormatInt(ps.chips, 10) + "\n"
	out += "FRAGMENTS " + strconv.Itoa(ps.fragments) + "\n"
	out += "POWER " + strconv.Itoa(ps.power) + "\n"
	out += "RACE " + strconv.FormatInt(ps.raceXP, 10) + "\n"
	out += "CAMPXP " + strconv.FormatInt(ps.campXP, 10) + "\n"
	out += "PVPXP " + strconv.FormatInt(ps.pvpXP, 10) + "\n"
	out += "MAXHP " + strconv.Itoa(maxHPFor(ps)) + "\n"
	out += "MAILCOUNT " + strconv.Itoa(len(ps.mailbox)) + "\n"
	for id := 1; id <= 11; id++ {
		if ps.upgrades[id] > 0 {
			out += "UPGRADE " + strconv.Itoa(id) + " " + strconv.Itoa(ps.upgrades[id]) + "\n"
		}
	}
	for id := 1; id <= 6; id++ {
		if ps.skillLvls[id] > 0 {
			out += "SKILLLVL " + strconv.Itoa(id) + " " + strconv.Itoa(ps.skillLvls[id]) + "\n"
		}
	}
	return out
}
