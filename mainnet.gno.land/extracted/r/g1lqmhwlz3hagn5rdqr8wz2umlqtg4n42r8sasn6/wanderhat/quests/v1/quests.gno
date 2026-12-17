// Package quests is the Wanderhat checker for the harder "Regular" tasks at
// each stop (taproom-2, seerhall-3 ...), and the home of gnome levels 1 to 10.
//
// Every quest reads the app's own public records for the signer, so a stamp
// can't be faked. One realm serves every quest key: each key is registered at
// the Hearth with this realm as its checker. It holds no state of its own.
package quests

import (
	"strconv"
	"strings"

	taproom "gno.land/r/g1vxsg6ht4nklaud70yaszcgkhc9ttancr9nlzzq/taproom/v2"
	seerhall "gno.land/r/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/hall"
	someday "gno.land/r/g15mhhh6zg05lnarruds46u690mpgjfxad0nlzah/someday"
	orgen "gno.land/r/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/orgen"
	rumble "gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
	undercroft "gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
	coblyn "gno.land/r/nym-coblyn000/coblyn/miner/v2"
	wugnot "gno.land/r/gnoland/wugnot"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

// Quest is one harder task at a stop.
type Quest struct {
	Key  string // stop key at the Hearth, e.g. "taproom-2"
	Stop string // the stop it deepens, e.g. "taproom"
	Tier int    // 2, 3 or 4
	Name string // short title
	Task string // what to do, in plain words
	Need int64  // how much of the counted thing is needed
	Unit string // what is counted, for "1 of 3 forecasts"
}

var quests = []Quest{
	{"taproom-2", "taproom", 2, "Taproom regular", "Earn 30 Taproom points: 10 for each round you play, 30 for a win", 30, "points"},
	{"taproom-3", "taproom", 3, "Taproom veteran", "Earn 100 Taproom points", 100, "points"},
	{"taproom-4", "taproom", 4, "Taproom every week", "Play Taproom two weeks in a row", 2, "weeks in a row"},

	{"seerhall-2", "seerhall", 2, "Seerhall regular", "Forecast 3 different Seerhall questions", 3, "forecasts"},
	{"seerhall-3", "seerhall", 3, "Seerhall settled", "Have one of your forecasts scored when its question is settled", 1, "scored"},
	{"seerhall-4", "seerhall", 4, "Seerhall sharp eye", "Climb above a Seerhall rating of 0 by forecasting well", 1, "rating"},

	{"someday-2", "someday", 2, "Someday regular", "Seal 3 time capsules in Someday", 3, "capsules"},
	{"someday-3", "someday", 3, "Someday delivered", "Have a capsule you sent opened by its reader", 1, "opened"},
	{"someday-4", "someday", 4, "Someday reader", "Open a time capsule someone sent you", 1, "opened"},

	{"orgen-2", "orgen", 2, "Orgen regular", "Vote in 3 Orgen rounds", 3, "votes"},
	{"orgen-3", "orgen", 3, "Orgen veteran", "Vote in 7 Orgen rounds", 7, "votes"},
	{"orgen-4", "orgen", 4, "Orgen forger", "Forge an encounter for the hero in Orgen", 1, "forged"},

	{"rumble-2", "rumble", 2, "Rumble winner", "Win a Realm Rumble match with one of your bots", 1, "wins"},
	{"rumble-3", "rumble", 3, "Rumble regular", "Play 10 Realm Rumble matches with your bots", 10, "matches"},
	{"rumble-4", "rumble", 4, "Rumble champion", "Win 5 Realm Rumble matches", 5, "wins"},

	{"undercroft-2", "undercroft", 2, "Undercroft explorer", "Explore 3 rooms of the Undercroft", 3, "rooms"},
	{"undercroft-3", "undercroft", 3, "Undercroft delver", "Explore 6 rooms of the Undercroft", 6, "rooms"},
	{"undercroft-4", "undercroft", 4, "Undercroft packrat", "Carry 3 different things out of the Undercroft", 3, "items"},

	{"coblyn-2", "coblyn", 2, "Coblyn miner", "Mine your first ore in Coblyn and collect it", 1, "mined"},
	{"coblyn-3", "coblyn", 3, "Coblyn season", "See your Coblyn mining season through to its end", 1, "seasons ended"},

	{"wugnot-2", "wugnot", 2, "Wugnot holder", "Hold 1 whole GNOT as wugnot", 1000000, "ugnot"},
}

// Levels: stamps needed for each level. 1 to 3 match the Hearth's own levels.
var levelAt = []int{3, 7, 13, 15, 17, 19, 21, 23, 25, 27}

// Names for levels 0 to 10. 0 to 2 match the Hearth's names.
var levelNames = []string{"Wanderer", "Regular", "Veteran", "Pathfinder", "Lorekeeper",
	"Hearthguard", "Tunnelwise", "Old Hat", "Elder", "Grand Elder", "Legend of the Tavern"}

// MaxLevel is the top level.
const MaxLevel = 10

// LevelFor gives the level for a number of stamps (0 to 10).
func LevelFor(stamps int) int {
	lvl := 0
	for i, n := range levelAt {
		if stamps >= n {
			lvl = i + 1
		}
	}
	return lvl
}

// LevelOf gives a gnome's level, 0 to 10. Other apps can gate on it.
func LevelOf(addr string) int { return LevelFor(hearth.StampCount(addr)) }

// LevelName is the title for a level.
func LevelName(lvl int) string {
	if lvl < 0 || lvl > MaxLevel {
		return ""
	}
	return levelNames[lvl]
}

// StampsFor is how many stamps a level needs (0 for level 0 or out of range).
func StampsFor(lvl int) int {
	if lvl < 1 || lvl > MaxLevel {
		return 0
	}
	return levelAt[lvl-1]
}

func find(key string) *Quest {
	for i := range quests {
		if quests[i].Key == key {
			return &quests[i]
		}
	}
	return nil
}

// Visit checks a quest for the signer and stamps their gnome.
func Visit(cur realm, key string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	q := find(key)
	if q == nil {
		panic("unknown quest: " + key)
	}
	have := progress(q, prev.Address())
	if have < q.Need {
		panic(q.Task + " first (you have " + i64(have) + " of " + i64(q.Need) + " " + q.Unit + ")")
	}
	hearth.Stamp(cross(cur), q.Key, q.Name+": "+i64(have)+" "+q.Unit)
}

// Ready reports whether the signer could Visit a quest now.
func Ready(addr address, key string) bool {
	q := find(key)
	return q != nil && progress(q, addr) >= q.Need
}

// progress counts the thing a quest needs, from the app's own records.
func progress(q *Quest, who address) int64 {
	switch q.Stop {
	case "taproom":
		lifetime, _, streak, _ := taproom.PlayerStats(who)
		if q.Key == "taproom-4" {
			return streak
		}
		return lifetime
	case "seerhall":
		parts := strings.Split(seerhall.PlayerInfo(who), "|")
		if len(parts) != 6 {
			return 0
		}
		switch q.Key {
		case "seerhall-2":
			return atoi(parts[4])
		case "seerhall-3":
			return atoi(parts[5])
		}
		r := atoi(parts[0])
		if r < 0 {
			return 0
		}
		return r
	case "someday":
		switch q.Key {
		case "someday-2":
			out := someday.OutboxJSON(who, 50)
			return int64(strings.Count(out, `"status":`) - strings.Count(out, `"status":"canceled"`))
		case "someday-3":
			return int64(strings.Count(someday.OutboxJSON(who, 50), `"status":"opened"`))
		}
		return int64(strings.Count(someday.InboxJSON(who, 50), `"status":"opened"`))
	case "orgen":
		h, ok := orgen.GetHand(who)
		if !ok {
			return 0
		}
		if q.Key == "orgen-4" {
			return int64(h.Forged)
		}
		return int64(h.Votes)
	case "rumble":
		var wins, played int64
		for _, name := range rumble.BotsOf(who) {
			e := rumble.GetBot(name)
			if e == nil || e.Owner != who {
				continue
			}
			wins += int64(e.Wins)
			played += int64(e.Wins + e.Losses + e.Draw)
		}
		if q.Key == "rumble-3" {
			return played
		}
		return wins
	case "undercroft":
		js := undercroft.PlayerJSON(who.String())
		if js == "null" || js == "" {
			return 0
		}
		if q.Key == "undercroft-4" {
			return int64(strings.Count(section(js, `"inventory":[`), `"glyph":`))
		}
		seen := section(js, `"seen":[`)
		if seen == "" {
			return 0
		}
		return int64(strings.Count(seen, "],[") + 1)
	case "coblyn":
		if q.Key == "coblyn-3" {
			if strings.Contains(coblyn.PlayerSeason(who), `"final":true`) {
				return 1
			}
			return 0
		}
		return numAfter(coblyn.State(who), `"mined":`)
	case "wugnot":
		return wugnot.BalanceOf(who)
	}
	return 0
}

// section returns the text of a JSON array that starts right after open,
// up to its matching close bracket ("" if it is missing or empty).
func section(js, open string) string {
	i := strings.Index(js, open)
	if i < 0 {
		return ""
	}
	s := js[i+len(open):]
	depth := 1
	for j := 0; j < len(s); j++ {
		switch s[j] {
		case '[':
			depth++
		case ']':
			depth--
			if depth == 0 {
				return s[:j]
			}
		}
	}
	return ""
}

// numAfter reads the whole number that follows key in a JSON text.
func numAfter(js, key string) int64 {
	i := strings.Index(js, key)
	if i < 0 {
		return 0
	}
	s := js[i+len(key):]
	j := 0
	for j < len(s) && (s[j] == '-' || (s[j] >= '0' && s[j] <= '9')) {
		j++
	}
	return atoi(s[:j])
}

func atoi(s string) int64 {
	n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil {
		return 0
	}
	return n
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func q(s string) string { return strconv.Quote(s) }

// QuestsJSON lists every quest.
func QuestsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i, x := range quests {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"key":` + q(x.Key) + `,"stop":` + q(x.Stop) + `,"tier":` + strconv.Itoa(x.Tier) +
			`,"name":` + q(x.Name) + `,"task":` + q(x.Task) + `,"need":` + i64(x.Need) + `,"unit":` + q(x.Unit) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

// ProgressJSON gives every quest's progress for one wallet, in one call:
// [{"key":"seerhall-2","have":1,"need":3,"stamped":false}, ...]
func ProgressJSON(addr address) string {
	var b strings.Builder
	b.WriteString("[")
	for i := range quests {
		x := &quests[i]
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"key":` + q(x.Key) + `,"have":` + i64(progress(x, addr)) + `,"need":` + i64(x.Need) +
			`,"stamped":` + strconv.FormatBool(hearth.HasStamp(addr.String(), x.Key)) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

// LevelJSON gives a gnome's level, title, stamps and what the next level needs.
func LevelJSON(addr string) string {
	n := hearth.StampCount(addr)
	lvl := LevelFor(n)
	next := StampsFor(lvl + 1)
	return `{"level":` + strconv.Itoa(lvl) + `,"name":` + q(LevelName(lvl)) + `,"stamps":` + strconv.Itoa(n) +
		`,"next":` + strconv.Itoa(next) + `,"max":` + strconv.Itoa(MaxLevel) + `}`
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Wanderhat quests\n\nHarder tasks at each stop. Each one is a stamp, checked from the app's own records. ")
	b.WriteString("Do the task, then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/quests/v1$help&func=Visit) with its key from the same wallet.\n\n")
	b.WriteString("| Key | Quest | Task |\n|---|---|---|\n")
	for _, x := range quests {
		b.WriteString("| " + x.Key + " | " + x.Name + " | " + x.Task + " |\n")
	}
	b.WriteString("\n## Levels\n\n| Level | Title | Stamps |\n|---|---|---|\n")
	for l := 1; l <= MaxLevel; l++ {
		b.WriteString("| " + strconv.Itoa(l) + " | " + LevelName(l) + " | " + strconv.Itoa(StampsFor(l)) + " |\n")
	}
	return b.String()
}
