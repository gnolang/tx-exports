// Package questlog is Quest Log, a build-in-public streak board for Gno.land.
//
// Builders pin a quest to the tavern board (a goal + a target number of
// days), then check in once per day with a short note and a proof link
// (commit, deployment, post). The realm tracks streaks on-chain, other
// builders endorse quests they respect, and the board renders a leaderboard.
// No coins are held or moved: the only asset is a public, tamper-evident
// record that you showed up every day.
//
// Built for the Gnome Tavern hackathon (DoraHacks), Onyx testnet.
package questlog

import (
	"strconv"
	"strings"
	"time"
)

type Quest struct {
	ID           int
	Owner        address
	Title        string
	Goal         string
	TargetDays   int
	CreatedDay   int64
	Checkins     int
	Streak       int
	BestStreak   int
	LastDay      int64
	Endorsements int
	Completed    bool
}

type Checkin struct {
	QuestID int
	Day     int64
	Note    string
	Proof   string
}

var (
	quests   []*Quest
	checkins []Checkin
	endorsed = map[string]bool{} // "<questID>:<address>" -> true
)

func today() int64 { return time.Now().Unix() / 86400 }

// nextStreak is the pure streak rule: same day is rejected by the caller,
// yesterday extends the streak, any older gap restarts it at 1.
func nextStreak(lastDay, day int64, streak int) int {
	if lastDay == day-1 {
		return streak + 1
	}
	return 1
}

func rank(streak int) string {
	switch {
	case streak >= 30:
		return "Tavern Legend"
	case streak >= 14:
		return "Quest Knight"
	case streak >= 7:
		return "Seasoned Adventurer"
	case streak >= 3:
		return "Regular"
	default:
		return "Newcomer"
	}
}

// StartQuest pins a new quest to the board and returns its id.
func StartQuest(cur realm, title, goal string, targetDays int) int {
	if len(title) < 3 || len(title) > 80 {
		panic("title must be 3-80 characters")
	}
	if len(goal) < 3 || len(goal) > 240 {
		panic("goal must be 3-240 characters")
	}
	if targetDays < 1 || targetDays > 365 {
		panic("targetDays must be 1-365")
	}
	q := &Quest{
		ID:         len(quests),
		Owner:      cur.Previous().Address(),
		Title:      title,
		Goal:       goal,
		TargetDays: targetDays,
		CreatedDay: today(),
		LastDay:    -1,
	}
	quests = append(quests, q)
	return q.ID
}

// CheckIn records today's proof of work for a quest. Only the quest owner
// can check in, once per UTC day.
func CheckIn(cur realm, questID int, note, proof string) int {
	q := mustQuest(questID)
	if cur.Previous().Address() != q.Owner {
		panic("only the quest owner can check in")
	}
	if q.Completed {
		panic("quest already completed")
	}
	if len(note) < 3 || len(note) > 200 {
		panic("note must be 3-200 characters")
	}
	if !strings.HasPrefix(proof, "https://") || len(proof) > 300 {
		panic("proof must be an https:// link")
	}
	day := today()
	if q.LastDay == day {
		panic("already checked in today")
	}
	q.Streak = nextStreak(q.LastDay, day, q.Streak)
	if q.Streak > q.BestStreak {
		q.BestStreak = q.Streak
	}
	q.LastDay = day
	q.Checkins++
	checkins = append(checkins, Checkin{QuestID: questID, Day: day, Note: note, Proof: proof})
	return q.Streak
}

// Endorse gives a quest a tavern toast. One endorsement per address per
// quest, and you cannot endorse your own quest.
func Endorse(cur realm, questID int) int {
	q := mustQuest(questID)
	caller := cur.Previous().Address()
	if caller == q.Owner {
		panic("cannot endorse your own quest")
	}
	key := strconv.Itoa(questID) + ":" + string(caller)
	if endorsed[key] {
		panic("already endorsed")
	}
	endorsed[key] = true
	q.Endorsements++
	return q.Endorsements
}

// CompleteQuest marks a quest done. The owner may complete it once the
// target number of check-in days is reached.
func CompleteQuest(cur realm, questID int) {
	q := mustQuest(questID)
	if cur.Previous().Address() != q.Owner {
		panic("only the quest owner can complete it")
	}
	if q.Checkins < q.TargetDays {
		panic("target days not reached yet")
	}
	q.Completed = true
}

func mustQuest(id int) *Quest {
	if id < 0 || id >= len(quests) {
		panic("quest not found")
	}
	return quests[id]
}

// QuestCount returns how many quests are on the board.
func QuestCount() int { return len(quests) }

// GetQuest returns a one-line summary of a quest.
func GetQuest(id int) string {
	q := mustQuest(id)
	return "#" + strconv.Itoa(q.ID) + " " + q.Title +
		" | streak " + strconv.Itoa(q.Streak) +
		" | checkins " + strconv.Itoa(q.Checkins) + "/" + strconv.Itoa(q.TargetDays) +
		" | endorsements " + strconv.Itoa(q.Endorsements) +
		" | " + rank(q.BestStreak)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Quest Log — the tavern streak board\n\n")
	b.WriteString("Pin a quest, check in every day with proof, keep the streak alive. ")
	b.WriteString("No coins held — just a public record that you showed up.\n\n")
	b.WriteString("**Quests:** " + strconv.Itoa(len(quests)) +
		" · **Check-ins:** " + strconv.Itoa(len(checkins)) + "\n\n")
	if len(quests) == 0 {
		b.WriteString("_The board is empty. Start the first quest with `StartQuest`._\n")
		return b.String()
	}
	// Leaderboard: best streak first, then most check-ins (insertion sort,
	// board sizes are small).
	order := make([]int, len(quests))
	for i := range order {
		order[i] = i
	}
	for i := 1; i < len(order); i++ {
		for j := i; j > 0 && better(quests[order[j]], quests[order[j-1]]); j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	b.WriteString("| # | Quest | Builder | Streak | Best | Check-ins | Toasts | Rank |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	for _, id := range order {
		q := quests[id]
		done := ""
		if q.Completed {
			done = " ✅"
		}
		b.WriteString("| " + strconv.Itoa(q.ID) + " | " + q.Title + done +
			" | " + string(q.Owner) +
			" | " + strconv.Itoa(q.Streak) +
			" | " + strconv.Itoa(q.BestStreak) +
			" | " + strconv.Itoa(q.Checkins) + "/" + strconv.Itoa(q.TargetDays) +
			" | " + strconv.Itoa(q.Endorsements) +
			" | " + rank(q.BestStreak) + " |\n")
	}
	b.WriteString("\n## Latest check-ins\n\n")
	start := len(checkins) - 10
	if start < 0 {
		start = 0
	}
	for i := len(checkins) - 1; i >= start; i-- {
		c := checkins[i]
		b.WriteString("- **" + quests[c.QuestID].Title + "** — " + c.Note +
			" ([proof](" + c.Proof + "))\n")
	}
	return b.String()
}

func better(a, b *Quest) bool {
	if a.BestStreak != b.BestStreak {
		return a.BestStreak > b.BestStreak
	}
	return a.Checkins > b.Checkins
}
