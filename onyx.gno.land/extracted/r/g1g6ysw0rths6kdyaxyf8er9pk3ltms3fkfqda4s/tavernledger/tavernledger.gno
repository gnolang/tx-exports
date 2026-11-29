// Package tavernledger — TavernLedger: an on-chain tavern economy for the
// Gnome Tavern Hackathon (Gno.land Onyx testnet).
//
// Patrons register at the tavern, earn Quest Coins (QC) by completing
// quests (daily check-ins and tavern riddles), level up as their tab grows,
// and compete on a fully on-chain leaderboard.
//
// Package path: gno.land/r/tavernledger
package tavernledger

import (
	"strings"
	"time"
)

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

// Patron is a registered tavern-goer with a nickname and a tab of Quest Coins.
type Patron struct {
	Name         string // display name, 3..24 chars
	JoinedAt     int64  // block timestamp of registration
	Coins        int64  // Quest Coins earned
	Quests       int    // quests completed
	RiddleStreak int    // consecutive riddles answered correctly
}

// Quest is a repeating check-in quest with a cooldown, or a one-shot riddle.
type Quest struct {
	ID       string
	Kind     string // "checkin" | "riddle"
	Reward   int64  // QC paid on completion
	Cooldown int64  // seconds between repeats (0 = one-shot)
	Riddle   string // for kind == "riddle"
	Answer   string // stored lowercase; never exposed on-chain
	SolvedBy map[string]bool
}

// LeaderEntry is one row of the leaderboard.
type LeaderEntry struct {
	Address string
	Name    string
	Coins   int64
	Quests  int
	Level   int
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

var patrons map[string]*Patron
var quests map[string]*Quest
var questOrder []string // stable ordering of quest IDs
var nameToAddr map[string]string
var checkinAt map[string]int64 // addr -> last daily-ale checkin timestamp

const (
	MinNameLen      = 3
	MaxNameLen      = 24
	RegisterBonus   = 10            // QC welcome drink
	CheckinCooldown = 60 * 60 * 20  // ~20h so a daily habit works
	CheckinReward   = 5             // QC per daily check-in
	RiddleReward    = 25            // QC per solved riddle
	LevelStep       = 50            // every 50 QC = +1 level
)

func init() {
	patrons = make(map[string]*Patron)
	quests = make(map[string]*Quest)
	nameToAddr = make(map[string]string)
	checkinAt = make(map[string]int64)

	addQuest(&Quest{ID: "daily-ale", Kind: "checkin", Reward: CheckinReward, Cooldown: CheckinCooldown})
	addQuest(&Quest{ID: "riddle-sphinx", Kind: "riddle", Reward: RiddleReward, Riddle: "What has keys but opens no locks?", Answer: "piano", SolvedBy: make(map[string]bool)})
	addQuest(&Quest{ID: "riddle-shadows", Kind: "riddle", Reward: RiddleReward, Riddle: "What follows you all day but disappears in the dark?", Answer: "shadow", SolvedBy: make(map[string]bool)})
}

func addQuest(q *Quest) {
	if _, ok := quests[q.ID]; !ok {
		questOrder = append(questOrder, q.ID)
	}
	quests[q.ID] = q
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

// Register joins the tavern under a nickname. Pays a welcome bonus of 10 QC.
// The first patron to register becomes the bartender.
func Register(cur realm, name string) {
	caller := cur.Previous().Address().String()
	if patrons[caller] != nil {
		panic("already registered")
	}
	name = strings.TrimSpace(name)
	if len(name) < MinNameLen || len(name) > MaxNameLen {
		panic("name must be 3..24 characters")
	}
	if other, taken := nameToAddr[name]; taken && other != caller {
		panic("name already taken")
	}
	patrons[caller] = &Patron{Name: name, JoinedAt: time.Now().Unix(), Coins: RegisterBonus}
	nameToAddr[name] = caller
}

// CompleteCheckin claims the daily-ale quest reward if off cooldown.
func CompleteCheckin(cur realm) {
	caller := cur.Previous().Address().String()
	p := mustPatron(caller)
	q := mustQuest("daily-ale")
	now := time.Now().Unix()
	if now-checkinAt[caller] < q.Cooldown {
		panic("daily-ale still on cooldown")
	}
	checkinAt[caller] = now
	p.Coins += q.Reward
	p.Quests++
}

// AnswerRiddle submits an answer for a riddle quest. Correct answers pay QC
// once per patron per riddle and advance the streak.
func AnswerRiddle(cur realm, questID, answer string) bool {
	caller := cur.Previous().Address().String()
	p := mustPatron(caller)
	q := mustQuest(questID)
	if q.Kind != "riddle" {
		panic("not a riddle")
	}
	if q.SolvedBy[caller] {
		panic("already solved this riddle")
	}
	if strings.EqualFold(strings.TrimSpace(answer), q.Answer) {
		q.SolvedBy[caller] = true
		p.Coins += q.Reward
		p.Quests++
		p.RiddleStreak++
		return true
	}
	p.RiddleStreak = 0
	return false
}

// AddRiddle lets the bartender (first registered patron) add a new riddle,
// keeping the tavern fresh.
func AddRiddle(cur realm, id, question, answer string) {
	requireBartender(cur.Previous().Address().String())
	if len(id) == 0 || len(question) == 0 || len(answer) == 0 {
		panic("id, question and answer required")
	}
	if quests[id] != nil {
		panic("quest id already exists")
	}
	addQuest(&Quest{
		ID: id, Kind: "riddle", Reward: RiddleReward,
		Riddle: question,
		Answer: strings.ToLower(strings.TrimSpace(answer)),
		SolvedBy: make(map[string]bool),
	})
}

// ---------------------------------------------------------------------------
// Queries
// ---------------------------------------------------------------------------

// GetPatron returns (name, coins, quests, level) for an address, or "" if unknown.
func GetPatron(addr string) (string, int64, int, int) {
	p := patrons[addr]
	if p == nil {
		return "", 0, 0, 0
	}
	return p.Name, p.Coins, p.Quests, levelOf(p.Coins)
}

// HasRegistered reports whether an address is a patron.
func HasRegistered(addr string) bool {
	return patrons[addr] != nil
}

// Leaderboard returns the top n patrons sorted by coins (desc), then by join
// time (asc) as a tiebreaker.
func Leaderboard(n int) []LeaderEntry {
	if n <= 0 {
		n = 10
	}
	out := make([]LeaderEntry, 0, len(patrons))
	for a, p := range patrons {
		out = append(out, LeaderEntry{Address: a, Name: p.Name, Coins: p.Coins, Quests: p.Quests, Level: levelOf(p.Coins)})
	}
	// insertion sort by coins desc, then join time asc (small n, no generics needed)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			a, b := out[j-1], out[j]
			if b.Coins > a.Coins || (b.Coins == a.Coins && patrons[b.Address].JoinedAt < patrons[a.Address].JoinedAt) {
				out[j-1], out[j] = b, a
			} else {
				break
			}
		}
	}
	if n > len(out) {
		n = len(out)
	}
	return out[:n]
}

// ListQuests returns quest metadata (no answers) as
// id|kind|reward|cooldown|question rows.
func ListQuests() []string {
	rows := make([]string, 0, len(questOrder))
	for _, id := range questOrder {
		q := quests[id]
		question := ""
		if q.Kind == "riddle" {
			question = q.Riddle
		}
		rows = append(rows, q.ID+"|"+q.Kind+"|"+itoa(int(q.Reward))+"|"+itoa(int(q.Cooldown))+"|"+question)
	}
	return rows
}

// CanCheckin reports whether addr may claim the daily-ale reward now.
func CanCheckin(addr string) bool {
	if patrons[addr] == nil {
		return false
	}
	return time.Now().Unix()-checkinAt[addr] >= CheckinCooldown
}

// Render renders a compact tavern board for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🍺 TavernLedger\n\n")
	b.WriteString("The Gnome Tavern's on-chain ledger of patrons, quests and glory.\n\n")
	b.WriteString("## Leaderboard\n\n")
	b.WriteString("| Rank | Patron | Coins | Quests | Level |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for i, e := range Leaderboard(10) {
		b.WriteString("| " + itoa(i+1) + " | " + e.Name + " | " + itoa(int(e.Coins)) + " | " + itoa(e.Quests) + " | " + itoa(e.Level) + " |\n")
	}
	b.WriteString("\n## Quests\n\n")
	for _, row := range ListQuests() {
		parts := strings.SplitN(row, "|", 5)
		b.WriteString("- **" + parts[0] + "** (" + parts[1] + ", " + parts[2] + " QC) " + parts[4] + "\n")
	}
	b.WriteString("\nRegister with `Register(\"YourName\")`, claim `CompleteCheckin()` daily, and answer riddles with `AnswerRiddle(id, guess)`.\n")
	return b.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func mustPatron(addr string) *Patron {
	p := patrons[addr]
	if p == nil {
		panic("register first")
	}
	return p
}

func mustQuest(id string) *Quest {
	q := quests[id]
	if q == nil {
		panic("unknown quest")
	}
	return q
}

func requireBartender(caller string) {
	if len(patrons) == 0 {
		panic("no patrons yet")
	}
	first := ""
	firstAt := int64(1 << 62)
	for a, p := range patrons {
		if p.JoinedAt < firstAt {
			firstAt = p.JoinedAt
			first = a
		}
	}
	if caller != first {
		panic("only the bartender (first patron) can do that")
	}
}

func levelOf(coins int64) int {
	return int(coins/LevelStep) + 1
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
