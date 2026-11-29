// TAP DOJO. Tap-to-train anime fighter game on Gno.land Onyx testnet.
// Tap your fighter to earn XP, train to raise tap power, beat the daily
// boss for a bonus, unlock new fighters as you level up, and climb the
// leaderboard. The realm is the source of truth for XP, level, tap
// power and unlocks.
//
// Economy (final): tap power starts at 1. Level n to n+1 needs 100*n
// XP (cumulative XP to reach level L is 50*L*(L-1)). Tap power is
// 1 + (level-1)/5 + training bonus. Training costs 100 XP times
// current tap power and gives +1 permanent tap power. The daily boss
// has 1000 HP, each tap deals tap power damage, winning pays +200 XP.
// Rare fighters unlock at level 5, Epic at 10, Legendary at 20.
// Energy is client-side only (1000 max, 1 per tap, 1/sec regen) and
// never touches the chain. Anti-cheat: at most 1000 taps per ClaimXP
// or BossFight call, and every claim costs a tx fee, so spam pays
// for itself.
//
// Testnet only. No gambling, no loot boxes, no yield promises, no
// real money. XP is a game number, not a token.
//
// Caller identity: every tx function reads the caller from
// cur.Previous().Address(), never from a frontend-supplied address.
// Tests call the internal functions directly with explicit addresses.
package tapdojo

import (
	"strconv"
	"strings"

	"chain/runtime"
)

const (
	bossMaxHP     = 1000
	bossWinBonus  = 200
	maxTapsClaim  = 1000
	trainBaseCost = 100
	blocksPerDay  = 14400 // ~1 day at ~6s per block
)

type playerState struct {
	user       address
	level      int
	xp         int64 // spendable XP balance
	totalEarned int64 // lifetime XP, drives level and leaderboard
	trainBonus int
	fighter    int // active fighter id
	unlocked   map[int]bool
	bossHP     int
	bossDay    int64
	bossWon    bool
}

var players = map[string]*playerState{}

// fighterDef is the static table of the 10 original fighters.
// Commons 1-3 are the starter pool. Rares unlock at level 5,
// Epics at 10, Legendary at 20.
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
	}
	panic("unknown fighter")
}

// unlockLevel is the level a fighter unlocks at. Commons are free.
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
	}
	panic("unknown fighter")
}

// levelFor returns the level for a lifetime XP total. Level n to n+1
// needs 100*n XP, so reaching level L needs 50*L*(L-1) total.
func levelFor(total int64) int {
	lvl := 1
	for {
		need := int64(50 * (lvl + 1) * lvl)
		if total >= need {
			lvl++
		} else {
			return lvl
		}
	}
}

// tapPowerOf is the tap power of a player: 1 + (level-1)/5 + bonus.
func tapPowerOf(ps *playerState) int {
	return 1 + (ps.level-1)/5 + ps.trainBonus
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
	ps.totalEarned += amount
	ps.level = levelFor(ps.totalEarned)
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
		bossHP:   bossMaxHP,
		bossDay:  runtime.ChainHeight() / blocksPerDay,
	}
	players[user.String()] = ps
}

// ClaimXP banks accumulated taps as XP. At most 1000 taps per call.
func ClaimXP(cur realm, taps int) {
	runtime.AssertOriginCall()
	claimXP(cur.Previous().Address(), taps)
}

func claimXP(user address, taps int) {
	if taps < 0 {
		panic("taps cannot be negative")
	}
	if taps > maxTapsClaim {
		panic("at most 1000 taps per claim")
	}
	ps := mustPlayer(user)
	addXP(ps, int64(taps*tapPowerOf(ps)))
}

// Train spends 100 XP times current tap power for +1 permanent tap power.
func Train(cur realm) {
	runtime.AssertOriginCall()
	train(cur.Previous().Address())
}

func train(user address) {
	ps := mustPlayer(user)
	cost := int64(trainBaseCost * tapPowerOf(ps))
	if ps.xp < cost {
		panic("not enough XP to train")
	}
	ps.xp -= cost
	ps.trainBonus++
}

// bossDayReset rolls the player's boss over to today when the day changed.
func bossDayReset(ps *playerState) {
	day := runtime.ChainHeight() / blocksPerDay
	if ps.bossDay != day {
		ps.bossDay = day
		ps.bossHP = bossMaxHP
		ps.bossWon = false
	}
}

// dealBossDamage applies damage to the player's daily boss. Winning
// pays the +200 XP bonus once per day.
func dealBossDamage(ps *playerState, damage int) {
	bossDayReset(ps)
	if ps.bossWon || ps.bossHP <= 0 {
		return
	}
	ps.bossHP -= damage
	if ps.bossHP <= 0 {
		ps.bossHP = 0
		ps.bossWon = true
		addXP(ps, bossWinBonus)
	}
}

// BossTap lands one tap of tap power damage on the daily boss.
func BossTap(cur realm) {
	runtime.AssertOriginCall()
	bossTap(cur.Previous().Address())
}

func bossTap(user address) {
	ps := mustPlayer(user)
	dealBossDamage(ps, tapPowerOf(ps))
}

// BossFight banks up to 1000 taps of boss damage in one tx.
func BossFight(cur realm, taps int) {
	runtime.AssertOriginCall()
	bossFight(cur.Previous().Address(), taps)
}

func bossFight(user address, taps int) {
	if taps < 0 {
		panic("taps cannot be negative")
	}
	if taps > maxTapsClaim {
		panic("at most 1000 taps per boss fight")
	}
	ps := mustPlayer(user)
	dealBossDamage(ps, taps*tapPowerOf(ps))
}

// UnlockFighter unlocks a fighter once the level threshold is met.
func UnlockFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	unlockFighter(cur.Previous().Address(), id)
}

func unlockFighter(user address, id int) {
	if id < 1 || id > 10 {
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
	if id < 1 || id > 10 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if !ps.unlocked[id] {
		panic("fighter not unlocked yet")
	}
	ps.fighter = id
}

// Leaderboard returns players sorted by lifetime XP, best first.
func Leaderboard() []*playerState {
	out := []*playerState{}
	for _, ps := range players {
		out = append(out, ps)
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].totalEarned > out[i].totalEarned {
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

// Render serves the read views. Player views take the address as a
// path suffix: "<addr>", "fighters/<addr>", "boss/<addr>".
// "leaderboard" is global.
func Render(path string) string {
	if path == "leaderboard" {
		out := ""
		for _, p := range Leaderboard() {
			out += "LEADER " + p.user.String() + " " + strconv.Itoa(int(p.totalEarned)) + " " + strconv.Itoa(p.level) + "\n"
		}
		return out
	}
	if path == "" {
		return "# TAP DOJO\n\nTap-to-train anime fighter game. Tap your fighter to earn XP, train to raise tap power, beat the daily boss for a +200 XP bonus, unlock new fighters as you level up, and climb the leaderboard. Player summary: Render(\"<your address>\"). Fighters: Render(\"fighters/<your address>\"). Boss: Render(\"boss/<your address>\"). Leaderboard: Render(\"leaderboard\").\n"
	}
	parts := strings.Split(path, "/")
	kind := parts[0]
	addrStr := ""
	if len(parts) > 1 {
		addrStr = parts[1]
	} else if kind != "fighters" && kind != "boss" {
		addrStr = kind
		kind = ""
	}
	if kind == "" {
		return renderPlayer(address(addrStr))
	}
	if kind == "fighters" {
		ps := findPlayer(address(addrStr))
		out := ""
		for id := 1; id <= 10; id++ {
			d := fighterDefByID(id)
			unlocked := 0
			if ps != nil && ps.unlocked[id] {
				unlocked = 1
			}
			out += "FIGHTER " + strconv.Itoa(id) + " " + d.name + " " + d.rarity + " " + strconv.Itoa(unlocked) + "\n"
		}
		return out
	}
	if kind == "boss" {
		ps := findPlayer(address(addrStr))
		if ps == nil {
			return "BOSS none\n"
		}
		bossDayReset(ps)
		return "BOSS " + strconv.Itoa(ps.bossHP) + " " + strconv.Itoa(bossMaxHP) + " " + strconv.FormatInt(ps.bossDay, 10) + " " + strconv.Itoa(boolToInt(ps.bossWon)) + "\n"
	}
	return ""
}

func renderPlayer(user address) string {
	ps := findPlayer(user)
	if ps == nil {
		return "PLAYER " + user.String() + "\nLEVEL 0\nXP 0\nTOTAL 0\nPOWER 0\nTRAINBONUS 0\nFIGHTER 0\nBOSSHP 0\nBOSSWON 0\n"
	}
	out := "PLAYER " + ps.user.String() + "\n"
	out += "LEVEL " + strconv.Itoa(ps.level) + "\n"
	out += "XP " + strconv.Itoa(int(ps.xp)) + "\n"
	out += "TOTAL " + strconv.Itoa(int(ps.totalEarned)) + "\n"
	out += "POWER " + strconv.Itoa(tapPowerOf(ps)) + "\n"
	out += "TRAINBONUS " + strconv.Itoa(ps.trainBonus) + "\n"
	out += "FIGHTER " + strconv.Itoa(ps.fighter) + "\n"
	out += "BOSSHP " + strconv.Itoa(ps.bossHP) + "\n"
	out += "BOSSWON " + strconv.Itoa(boolToInt(ps.bossWon)) + "\n"
	return out
}
