package tavernbrawl

// tavernbrawl.gno is the realm: the tavern's books, its bosses, and the
// transactions that change them. The page it renders is in render.gno, and
// the swing-by-swing engine is in combat.gno.
//
// Nothing here moves coins or tokens. Gold is a tavern score, a number in
// this realm's state, so a brawl can never cost a visitor a single ugnot.

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
)

const (
	// MaxLogs is how many recent bouts the tavern keeps for replay.
	MaxLogs = 30
	// MinNameLen and MaxNameLen bound a fighter's name.
	MinNameLen = 3
	MaxNameLen = 24
	// MaxLevel caps the ladder so the numbers stay readable.
	MaxLevel = 20
	// Duel spoils.
	XPDuelWin  = 40
	XPDuelLoss = 10
	GoldDuelWin = 15
	// MaxLevelGap keeps duels meaningful: no farming a level-1 rookie.
	MaxLevelGap = 3
)

// Boss is one of the cellar's three champions.
type Boss struct {
	Name  string
	HP    int
	ATK   int
	DEF   int
	SPD   int
	Purse int
	XP    int
	Taunt string
}

// bosses is the ladder, weakest first. A fighter must beat them in order.
var bosses = []Boss{
	{
		Name: "Cellar Rat", HP: 60, ATK: 8, DEF: 2, SPD: 6, Purse: 25, XP: 40,
		Taunt: "It has eaten three ledgers and half a candle.",
	},
	{
		Name: "One-Eyed Bartender", HP: 120, ATK: 12, DEF: 4, SPD: 7, Purse: 80, XP: 120,
		Taunt: "He pours with one hand and swings with the other.",
	},
	{
		Name: "The Barrel King", HP: 220, ATK: 16, DEF: 6, SPD: 8, Purse: 250, XP: 300,
		Taunt: "A throne of oak, a crown of hoops, and no patience at all.",
	},
}

// Fighter is a player's character. Stats are seeded from the owner's address
// and the block it joined on, then grow with experience.
type Fighter struct {
	Name     string
	Owner    address
	XP       int
	Wins     int
	Losses   int
	BossWins int
	Gold     int
	// BossMask marks the bosses already beaten once, so only the first clear
	// pays experience.
	BossMask     uint8
	BossesBeaten int
	Fights       int
	Streak       int
	BestStreak   int
	JoinedAt     int64
	LastFight    int64
	BaseATK      int
	BaseDEF      int
	BaseSPD      int
}

// BattleLog is one replayable bout.
type BattleLog struct {
	ID     uint64
	Kind   string // "boss" or "duel"
	Height int64
	A      string
	B      string
	AAddr  address
	BAddr  address
	Winner string
	Loser  string
	Rounds int
	Lines  []string
}

// Card is the read-only view another realm may query.
type Card struct {
	Name         string
	Level        int
	Wins         int
	Losses       int
	BossWins     int
	Gold         int
	BossesBeaten int
}

var (
	fighters   = make(map[address]*Fighter)
	takenNames = make(map[string]bool)
	logs       = make([]*BattleLog, 0, MaxLogs)
	nextLogID  uint64 = 1
	battles    int
	goldWon    int
)

// Register enrolls the caller as a fighter. One address, one fighter, one
// name (case-insensitive), forever.
func Register(cur realm, name string) {
	requireWallet(cur, "register")
	caller := cur.Previous().Address()
	clean := cleanName(name)
	requireNewFighter(caller, strings.ToLower(clean))

	height := runtime.ChainHeight()
	seed := fnv1a(caller.String() + "|" + strconv.FormatInt(height, 10))
	f := &Fighter{
		Name:     clean,
		Owner:    caller,
		BaseATK:  10 + int(seed%4),       // 10..13
		BaseDEF:  3 + int((seed>>8)%3),   // 3..5
		BaseSPD:  4 + int((seed>>16)%5),  // 4..8
		JoinedAt: height,
		LastFight: height,
	}
	fighters[caller] = f
	takenNames[strings.ToLower(clean)] = true

	chain.Emit("FighterRegistered", "owner", caller.String(), "name", clean)
}

// FightBoss sends the caller's fighter against boss number bossID (1-based).
// Bosses must be beaten in order. The first clear pays experience; every win
// pays the purse.
func FightBoss(cur realm, bossID int) uint64 {
	requireWallet(cur, "fight")
	caller := cur.Previous().Address()
	f := mustFighter(caller)
	requireBoss(f, bossID)

	boss := bosses[bossID-1]
	height := runtime.ChainHeight()
	battles++
	nonce := strconv.Itoa(battles)
	res := fight(
		statsOf(f),
		Combatant{Name: boss.Name, MaxHP: boss.HP, HP: boss.HP, ATK: boss.ATK, DEF: boss.DEF, SPD: boss.SPD},
		battleSeed(height, caller.String(), boss.Name, nonce),
	)

	f.Fights++
	f.LastFight = height
	won := res.Winner == f.Name
	if won {
		f.BossWins++
		f.Gold += boss.Purse
		goldWon += boss.Purse
		mask := uint8(1) << uint(bossID-1)
		if f.BossMask&mask == 0 {
			f.BossMask |= mask
			f.XP += boss.XP
		}
		if bossID == f.BossesBeaten+1 {
			f.BossesBeaten++
		}
		chain.Emit(
			"BossDefeated",
			"fighter", caller.String(),
			"boss", boss.Name,
			"gold", strconv.Itoa(boss.Purse),
		)
	} else {
		// A loss to a boss is a lesson: a little experience, no gold.
		f.XP += boss.XP / 10
		chain.Emit("BossWon", "fighter", caller.String(), "boss", boss.Name)
	}

	return recordLog("boss", height, caller, callersZero(), f.Name, boss.Name, res)
}

// Duel settles a bout between the caller and another registered fighter.
// Both sides must be within MaxLevelGap levels of each other.
func Duel(cur realm, opponent address) uint64 {
	requireWallet(cur, "duel")
	caller := cur.Previous().Address()
	a := mustFighter(caller)
	b := mustFighter(opponent)
	requireDuelable(caller, a, b, opponent)

	height := runtime.ChainHeight()
	battles++
	res := fight(
		statsOf(a),
		statsOf(b),
		battleSeed(height, caller.String(), opponent.String(), strconv.Itoa(battles)),
	)

	a.Fights++
	b.Fights++
	a.LastFight = height
	b.LastFight = height

	if res.Winner == a.Name {
		a.Wins++
		a.Streak++
		if a.Streak > a.BestStreak {
			a.BestStreak = a.Streak
		}
		a.XP += XPDuelWin
		a.Gold += GoldDuelWin
		goldWon += GoldDuelWin
		b.Losses++
		b.Streak = 0
		b.XP += XPDuelLoss
		chain.Emit("DuelResolved", "winner", caller.String(), "loser", opponent.String(), "rounds", strconv.Itoa(res.Rounds))
	} else {
		b.Wins++
		b.Streak++
		if b.Streak > b.BestStreak {
			b.BestStreak = b.Streak
		}
		b.XP += XPDuelWin
		b.Gold += GoldDuelWin
		goldWon += GoldDuelWin
		a.Losses++
		a.Streak = 0
		a.XP += XPDuelLoss
		chain.Emit("DuelResolved", "winner", opponent.String(), "loser", caller.String(), "rounds", strconv.Itoa(res.Rounds))
	}

	return recordLog("duel", height, caller, opponent, a.Name, b.Name, res)
}

// CardOf is the read-only view for other realms and clients.
func CardOf(addr address) (Card, bool) {
	f, ok := fighters[addr]
	if !ok {
		return Card{}, false
	}
	return Card{
		Name:         f.Name,
		Level:        levelOf(f.XP),
		Wins:         f.Wins,
		Losses:       f.Losses,
		BossWins:     f.BossWins,
		Gold:         f.Gold,
		BossesBeaten: f.BossesBeaten,
	}, true
}

// FighterCount, BattleCount and GoldWon are simple stats for pages and other
// realms.
func FighterCount() int { return len(fighters) }
func BattleCount() int  { return battles }
func GoldWon() int      { return goldWon }

// --- internals ---------------------------------------------------------

func recordLog(kind string, height int64, aAddr, bAddr address, aName, bName string, res BattleResult) uint64 {
	id := nextLogID
	nextLogID++
	l := &BattleLog{
		ID:     id,
		Kind:   kind,
		Height: height,
		A:      aName,
		B:      bName,
		AAddr:  aAddr,
		BAddr:  bAddr,
		Winner: res.Winner,
		Loser:  res.Loser,
		Rounds: res.Rounds,
		Lines:  res.Lines,
	}
	logs = append(logs, l)
	if len(logs) > MaxLogs {
		logs = logs[1:]
	}
	return id
}

func statsOf(f *Fighter) Combatant {
	lvl := levelOf(f.XP)
	hp := 100 + (lvl-1)*12
	return Combatant{
		Name:  f.Name,
		MaxHP: hp,
		HP:    hp,
		ATK:   f.BaseATK + (lvl-1)*2,
		DEF:   f.BaseDEF + (lvl-1),
		SPD:   f.BaseSPD,
	}
}

func levelOf(xp int) int {
	lvl := 1 + xp/100
	if lvl > MaxLevel {
		lvl = MaxLevel
	}
	if lvl < 1 {
		lvl = 1
	}
	return lvl
}

func xpIntoLevel(xp int) int {
	return xp % 100
}

func mustFighter(addr address) *Fighter {
	f, ok := fighters[addr]
	if !ok {
		panic("tavern: no fighter at " + addr.String())
	}
	return f
}

func requireWallet(cur realm, action string) {
	if !cur.Previous().IsUserCall() {
		panic("tavern: " + action + " from a wallet, not from a contract")
	}
}

func cleanName(name string) string {
	clean := strings.TrimSpace(name)
	if len(clean) < MinNameLen || len(clean) > MaxNameLen {
		panic("tavern: a name is 3 to 24 characters")
	}
	if !validName(clean) {
		panic("tavern: names use letters, digits, spaces, - _ and '")
	}
	return clean
}

func requireNewFighter(addr address, nameKey string) {
	if _, ok := fighters[addr]; ok {
		panic("tavern: this address already has a fighter")
	}
	if takenNames[nameKey] {
		panic("tavern: that name is already over the door")
	}
}

func requireBoss(f *Fighter, bossID int) {
	if bossID < 1 || bossID > len(bosses) {
		panic("tavern: there is no boss " + strconv.Itoa(bossID))
	}
	if bossID > f.BossesBeaten+1 {
		panic("tavern: beat the earlier bosses first")
	}
}

func requireDuelable(caller address, a, b *Fighter, opponent address) {
	if caller == opponent {
		panic("tavern: you cannot brawl yourself")
	}
	la, lb := levelOf(a.XP), levelOf(b.XP)
	if la-lb > MaxLevelGap || lb-la > MaxLevelGap {
		panic("tavern: pick a fighter within " + strconv.Itoa(MaxLevelGap) + " levels")
	}
}

func validName(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c >= 'a' && c <= 'z':
		case c >= 'A' && c <= 'Z':
		case c >= '0' && c <= '9':
		case c == ' ' || c == '-' || c == '_' || c == '\'':
		default:
			return false
		}
	}
	if strings.HasPrefix(s, " ") || strings.HasSuffix(s, " ") {
		return false
	}
	return true
}

// callersZero is the empty address for a bout's second side.
func callersZero() address {
	return address("")
}
