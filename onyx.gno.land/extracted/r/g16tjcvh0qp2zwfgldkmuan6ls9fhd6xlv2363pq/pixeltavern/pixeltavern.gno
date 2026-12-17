// Package pixeltavern implements Pixel Tavern Heroes, a tiny on-chain
// pixel-adventure game that lives entirely inside one Gno.land realm.
//
// Players register a hero bound to their wallet address, then come back
// once a day (UTC) to roll the tavern dice against a monster. Winning
// earns XP and gold, losing still earns a little XP, and consecutive
// daily quests build a streak bonus. The leaderboard is rendered as
// Markdown by Render, so the smart contract is the web page: no
// frontend, no server, no database.
//
// Built for the Gnome Tavern Hackathon on DoraHacks.
package pixeltavern

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"
)

// Hero is one player's persistent character.
type Hero struct {
	Name        string
	XP          int
	Gold        int
	Wins        int
	Battles     int
	Streak      int   // consecutive days with a completed quest
	LastQuest   int64 // UTC day number of the last quest, 0 = never
	JoinedBlock int64
}

var (
	heroes     = map[string]*Hero{} // address string -> hero
	heroAddrs  []string             // registration order, for iteration
	questCount int
)

// monsters the dice can summon, weakest first.
var monsters = []struct {
	name  string
	power int // hero roll must beat this
	xp    int
	gold  int
}{
	{"Slime", 3, 10, 5},
	{"Cave Bat", 5, 14, 8},
	{"Goblin", 7, 20, 12},
	{"Skeleton", 9, 28, 18},
	{"Orc Brute", 11, 38, 26},
	{"Dark Knight", 13, 55, 40},
	{"Pixel Dragon", 16, 90, 75},
}

// RegisterHero creates a hero for the caller's address. One hero per
// address; registering twice panics.
func RegisterHero(cur realm, name string) string {
	runtime.AssertOriginCall()
	addr := cur.Previous().Address().String()
	if heroes[addr] != nil {
		panic("you already have a hero in this tavern")
	}
	name = sanitizeName(name)
	if name == "" {
		panic("hero name must be 1-24 visible characters")
	}
	h := &Hero{Name: name, JoinedBlock: runtime.ChainHeight()}
	heroes[addr] = h
	heroAddrs = append(heroAddrs, addr)
	return "Welcome to Pixel Tavern, " + name + "! Come back every day and call DailyQuest to fight."
}

// DailyQuest fights today's monster. Callable once per UTC day per hero.
// The dice roll is derived from the block height, the hero address and
// the day number, so it is fully determined on-chain and anyone can
// recompute it. Higher level heroes roll with a small bonus.
func DailyQuest(cur realm) string {
	runtime.AssertOriginCall()
	addr := cur.Previous().Address().String()
	h := getHero(addr)
	if h == nil {
		panic("no hero yet: call RegisterHero first")
	}
	today := time.Now().Unix() / 86400
	if h.LastQuest == today {
		panic("today's quest is done; the tavern dice rest until tomorrow (UTC)")
	}
	if h.LastQuest == today-1 {
		h.Streak++
	} else {
		h.Streak = 1
	}
	h.LastQuest = today
	h.Battles++
	questCount++

	seed := uint64(runtime.ChainHeight())*2654435761 + uint64(today)*40503 + hashAddr(addr)
	monster := monsters[int(seed>>8)%len(monsters)]
	roll := int(seed%20) + 1 + levelOf(h.XP)/2 // d20 + level bonus
	streakBonus := h.Streak - 1
	if streakBonus > 10 {
		streakBonus = 10
	}

	var result string
	if roll > monster.power {
		xp := monster.xp + streakBonus
		gold := monster.gold + streakBonus
		h.XP += xp
		h.Gold += gold
		h.Wins++
		result = "Victory! " + h.Name + " rolled " + strconv.Itoa(roll) +
			" and defeated the " + monster.name + " (power " + strconv.Itoa(monster.power) +
			"). +" + strconv.Itoa(xp) + " XP, +" + strconv.Itoa(gold) + " gold."
	} else {
		xp := 4 + streakBonus
		h.XP += xp
		result = "Defeat. " + h.Name + " rolled " + strconv.Itoa(roll) +
			" but the " + monster.name + " (power " + strconv.Itoa(monster.power) +
			") was stronger. +" + strconv.Itoa(xp) + " XP for trying."
	}
	return result + " Level " + strconv.Itoa(levelOf(h.XP)) +
		", XP " + strconv.Itoa(h.XP) + ", gold " + strconv.Itoa(h.Gold) +
		", streak " + strconv.Itoa(h.Streak) + " day(s)."
}

// HeroOf returns a hero's stats as a readable line, or "" if none.
func HeroOf(addr string) string {
	h := getHero(addr)
	if h == nil {
		return ""
	}
	return h.Name + " - level " + strconv.Itoa(levelOf(h.XP)) +
		", XP " + strconv.Itoa(h.XP) + ", gold " + strconv.Itoa(h.Gold) +
		", wins " + strconv.Itoa(h.Wins) + "/" + strconv.Itoa(h.Battles) +
		", streak " + strconv.Itoa(h.Streak)
}

// Stats returns (heroes, quests fought).
func Stats() (int, int) {
	return len(heroAddrs), questCount
}

func getHero(addr string) *Hero {
	return heroes[addr]
}

// levelOf: level n needs 50*n*(n-1)/2 XP, so early levels come fast.
func levelOf(xp int) int {
	lvl := 1
	for 50*lvl*(lvl+1)/2 <= xp {
		lvl++
	}
	return lvl
}

func hashAddr(addr string) uint64 {
	var h uint64 = 1469598103934665603
	for i := 0; i < len(addr); i++ {
		h ^= uint64(addr[i])
		h *= 1099511628211
	}
	return h
}

// sanitizeName keeps names safe for Markdown tables: strips pipes,
// brackets and control characters, caps length at 24.
func sanitizeName(name string) string {
	name = strings.TrimSpace(name)
	var b strings.Builder
	for _, r := range name {
		if r < 32 || r == '|' || r == '[' || r == ']' || r == '`' || r == '*' || r == '_' || r == '<' || r == '>' {
			continue
		}
		b.WriteRune(r)
		if b.Len() >= 24 {
			break
		}
	}
	return strings.TrimSpace(b.String())
}

// Render is the realm's UI on gnoweb.
//   - ""           leaderboard + how to play
//   - "hero/<g1>"  one hero's character sheet
func Render(path string) string {
	if strings.HasPrefix(path, "hero/") {
		return renderHero(strings.TrimPrefix(path, "hero/"))
	}
	return renderBoard()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Pixel Tavern Heroes\n\n")
	b.WriteString("A tiny pixel-adventure game that lives entirely on-chain. ")
	b.WriteString("Register a hero, fight one monster a day, climb the board.\n\n")
	b.WriteString("**Heroes:** " + strconv.Itoa(len(heroAddrs)) +
		" · **Quests fought:** " + strconv.Itoa(questCount) + "\n\n")

	type row struct {
		addr string
		h    *Hero
	}
	var rows []row
	for _, addr := range heroAddrs {
		rows = append(rows, row{addr, heroes[addr]})
	}
	// insertion sort by XP desc, then gold desc (boards stay small)
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0; j-- {
			a, c := rows[j-1].h, rows[j].h
			if a.XP > c.XP || (a.XP == c.XP && a.Gold >= c.Gold) {
				break
			}
			rows[j-1], rows[j] = rows[j], rows[j-1]
		}
	}

	b.WriteString("## Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("No heroes yet. Be the first to register.\n\n")
	} else {
		b.WriteString("| # | Hero | Level | XP | Gold | Wins | Streak |\n")
		b.WriteString("|---|------|-------|----|------|------|--------|\n")
		for i, r := range rows {
			if i >= 50 {
				break
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + r.h.Name +
				" | " + strconv.Itoa(levelOf(r.h.XP)) +
				" | " + strconv.Itoa(r.h.XP) +
				" | " + strconv.Itoa(r.h.Gold) +
				" | " + strconv.Itoa(r.h.Wins) + "/" + strconv.Itoa(r.h.Battles) +
				" | " + strconv.Itoa(r.h.Streak) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How to play\n\n")
	b.WriteString("1. Open the **Actions** tab and call `RegisterHero` with your hero name.\n")
	b.WriteString("2. Call `DailyQuest` once a day (UTC) to roll a d20 against a monster.\n")
	b.WriteString("3. Win XP and gold, keep your daily streak alive for bonus rewards, and level up for a bigger dice bonus.\n\n")
	b.WriteString("Monsters range from a humble Slime to the Pixel Dragon. ")
	b.WriteString("Every roll is derived from the block height, your address and the day, so anyone can verify it on-chain.\n")
	return b.String()
}

func renderHero(addr string) string {
	h := getHero(addr)
	if h == nil {
		return "# No hero here\n\nNo hero is registered for `" + addr + "` yet.\n"
	}
	var b strings.Builder
	b.WriteString("# " + h.Name + "\n\n")
	b.WriteString("- **Level:** " + strconv.Itoa(levelOf(h.XP)) + "\n")
	b.WriteString("- **XP:** " + strconv.Itoa(h.XP) + "\n")
	b.WriteString("- **Gold:** " + strconv.Itoa(h.Gold) + "\n")
	b.WriteString("- **Record:** " + strconv.Itoa(h.Wins) + " wins / " + strconv.Itoa(h.Battles) + " battles\n")
	b.WriteString("- **Daily streak:** " + strconv.Itoa(h.Streak) + " day(s)\n")
	b.WriteString("- **Joined at block:** " + strconv.FormatInt(h.JoinedBlock, 10) + "\n")
	b.WriteString("- **Address:** `" + addr + "`\n")
	return b.String()
}
