// Package dayforge is Dayforge: a daily streak realm for Gno.land.
//
// Show up once a day, forge your streak. Check in on consecutive UTC
// days to grow your current streak; miss a day and it restarts at 1,
// while your longest streak and total check-ins stay on record.
// Set a public goal, climb the leaderboard, and keep the forge hot.
//
// No tokens are held, sent, or wagered by this realm. It only records
// attendance. Built for the Gnome Tavern Hackathon (DoraHacks).
package dayforge

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxGoalLen  = 140
	secondsDay  = 86400
	leaderboard = 20
)

type Forger struct {
	addr    address
	goal    string
	current int
	longest int
	total   int
	lastDay int64 // UTC day number (unix seconds / 86400), 0 = never
}

var (
	forgers    []*Forger
	totalCheck int
)

func find(addr address) *Forger {
	for _, f := range forgers {
		if f.addr == addr {
			return f
		}
	}
	return nil
}

func today() int64 {
	return time.Now().Unix() / secondsDay
}

// checkInAt is the pure streak logic, split out so tests can drive it
// with explicit days instead of block time. It panics (reverting the
// transaction) on a same-day repeat, so a streak can never be farmed
// by checking in twice in one UTC day.
func checkInAt(addr address, day int64) int {
	f := find(addr)
	if f == nil {
		f = &Forger{addr: addr}
		forgers = append(forgers, f)
	}
	if f.lastDay == day {
		panic("already checked in today (UTC); come back tomorrow")
	}
	if f.lastDay == day-1 {
		f.current++
	} else {
		f.current = 1
	}
	if f.current > f.longest {
		f.longest = f.current
	}
	f.total++
	f.lastDay = day
	totalCheck++
	return f.current
}

// CheckIn records today's attendance for the caller and returns the
// caller's new current streak.
func CheckIn(cur realm) int {
	return checkInAt(cur.Previous().Address(), today())
}

// SetGoal sets the caller's public goal shown on the leaderboard.
func SetGoal(cur realm, goal string) {
	setGoalAt(cur.Previous().Address(), goal)
}

func setGoalAt(addr address, goal string) {
	goal = strings.TrimSpace(goal)
	if goal == "" {
		panic("goal must not be empty")
	}
	if len(goal) > maxGoalLen {
		panic("goal too long (max " + strconv.Itoa(maxGoalLen) + " chars)")
	}
	f := find(addr)
	if f == nil {
		f = &Forger{addr: addr}
		forgers = append(forgers, f)
	}
	f.goal = goal
}

// Stats returns (registered forgers, total check-ins).
func Stats() (int, int) {
	return len(forgers), totalCheck
}

// sorted returns forgers ranked by current streak, then longest,
// then total. Insertion sort: the board is small and this keeps
// Render deterministic without extra imports.
func sorted() []*Forger {
	out := make([]*Forger, len(forgers))
	copy(out, forgers)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && ranksAbove(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func ranksAbove(a, b *Forger) bool {
	if a.current != b.current {
		return a.current > b.current
	}
	if a.longest != b.longest {
		return a.longest > b.longest
	}
	return a.total > b.total
}

func medal(rank int) string {
	switch rank {
	case 1:
		return "🥇"
	case 2:
		return "🥈"
	case 3:
		return "🥉"
	}
	return "🔥"
}

// Render is the realm's public page: leaderboard at the root,
// one forger's profile at /<g1-address>.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path != "" {
		return renderProfile(address(path))
	}
	out := "# 🔥 Dayforge\n\n"
	out += "Show up once a day. Forge your streak.\n\n"
	out += "Call `CheckIn` once per UTC day to grow your streak, "
	out += "`SetGoal` to pin a public goal next to your name. "
	out += "Miss a day and the current streak restarts at 1 — "
	out += "your longest streak and total check-ins stay forever.\n\n"
	out += ufmt.Sprintf("**%d forgers · %d total check-ins**\n\n", len(forgers), totalCheck)
	if len(forgers) == 0 {
		out += "The forge is cold. Be the first to check in.\n"
		return out
	}
	out += "## Leaderboard\n\n"
	out += "| Rank | Forger | Streak | Longest | Total | Goal |\n"
	out += "|---|---|---|---|---|---|\n"
	board := sorted()
	shown := len(board)
	if shown > leaderboard {
		shown = leaderboard
	}
	for i := 0; i < shown; i++ {
		f := board[i]
		goal := f.goal
		if goal == "" {
			goal = "—"
		}
		out += ufmt.Sprintf("| %s %d | %s | %d | %d | %d | %s |\n",
			medal(i+1), i+1, f.addr, f.current, f.longest, f.total,
			sanitize.Block(goal))
	}
	return out
}

func renderProfile(addr address) string {
	f := find(addr)
	if f == nil {
		return "# 🔥 Dayforge\n\nNo forger at `" + string(addr) + "` yet. Call `CheckIn` to start a streak.\n"
	}
	out := "# 🔥 Dayforge\n\n"
	out += ufmt.Sprintf("## %s\n\n", f.addr)
	if f.goal != "" {
		out += sanitize.Block(f.goal) + "\n\n"
	}
	out += ufmt.Sprintf("- Current streak: **%d day(s)**\n", f.current)
	out += ufmt.Sprintf("- Longest streak: **%d day(s)**\n", f.longest)
	out += ufmt.Sprintf("- Total check-ins: **%d**\n", f.total)
	return out
}
