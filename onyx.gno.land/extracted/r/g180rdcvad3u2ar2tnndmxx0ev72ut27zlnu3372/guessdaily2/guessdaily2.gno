package guessdaily2

import "strconv"

// GuessDaily v2 is a daily number-guessing game realm.
//
// Every day has one secret number between 1 and 100, chosen by the
// owner (the deployer) when starting the day with SetDay. The secret
// is never derived from public data, so it cannot be computed from
// the code. Players call Guess(n); the realm replies "too low" /
// "too high" / "correct", counts attempts per player, and keeps a
// leaderboard of the day's winners (fewest guesses wins; first win
// wins ties).
//
// New in v2:
//   - A waiting state: before the owner starts the first day (and
//     the realm renders a clear "waiting" board instead of guessing
//     against a placeholder secret), Guess is closed with an
//     explicit message.
//   - Player statistics across days: cumulative points, total wins,
//     best (fewest-guesses) win, and a consecutive-day win streak.
//   - An all-time leaderboard ranked by points.
//   - A richer Render board: today's totals, today's winners table,
//     the most recent guesses, and the all-time table.
//   - Day rollover guards: the day number must strictly increase,
//     and per-day counters (including total guesses) reset cleanly.
//
// Scoring: a win in k guesses earns max(10, 100 - 5*(k-1)) points,
// so a first-guess win is worth 100 and every extra guess costs 5.
//
// Caller identity uses the threaded `cur realm` parameter
// (cur.Previous().Address()), the v1.8.0 idiom — never tx.origin.

// playerStats is one player's all-time record.
type playerStats struct {
	points       int   // cumulative points across all wins
	wins         int   // total days won
	best         int   // fewest guesses in a win; 0 = never won
	streak       int   // consecutive winning days
	lastWinDay   int64 // day number of the most recent win
	totalGuesses int   // guesses across all days
}

var (
	owner      address
	day        int64
	secret     int
	dayActive  bool
	attempts   map[address]int // guesses per player today
	winners    map[address]int // today's winners -> guesses used
	winOrder   []address       // today's winners in win order
	totalToday int             // all guesses today
	recent     []string        // most recent guess events today
	stats      map[address]playerStats
)

// recentCap bounds the recent-guesses feed kept in state.
const recentCap = 10

func init(cur realm) {
	owner = cur.Previous().Address()
	day = 0
	dayActive = false // guessing opens when the owner starts day 1
	attempts = make(map[address]int)
	winners = make(map[address]int)
	stats = make(map[address]playerStats)
}

// SetDay starts a new day (owner only) with a secret number the owner
// chooses (1..100). The day number must strictly increase, so a live
// day can never be silently reset. Per-day state resets; all-time
// player statistics are kept.
func SetDay(cur realm, d int64, s int) string {
	if cur.Previous().Address() != owner {
		return "error: only the owner can start a new day"
	}
	if s < 1 || s > 100 {
		return "error: secret must be between 1 and 100"
	}
	if d <= day {
		return "error: day must be greater than the current day (" + strconv.FormatInt(day, 10) + ")"
	}
	day = d
	secret = s
	dayActive = true
	attempts = make(map[address]int)
	winners = make(map[address]int)
	winOrder = nil
	totalToday = 0
	recent = nil
	return "day " + strconv.FormatInt(d, 10) + " started"
}

// Guess tries a number. Returns a hint, or the win message with the
// points earned and the player's current win streak.
func Guess(cur realm, n int) string {
	if !dayActive {
		return "error: no active day yet — waiting for the owner to start the day"
	}
	if n < 1 || n > 100 {
		return "error: guess a number between 1 and 100"
	}
	caller := cur.Previous().Address()
	if _, won := winners[caller]; won {
		return "you already won today"
	}
	attempts[caller]++
	totalToday++
	st := stats[caller]
	st.totalGuesses++

	result := "correct"
	if n < secret {
		result = "too low"
	} else if n > secret {
		result = "too high"
	}
	pushRecent(caller, n, result)

	if result != "correct" {
		stats[caller] = st
		return result
	}

	used := attempts[caller]
	winners[caller] = used
	winOrder = append(winOrder, caller)
	pts := pointsFor(used)
	st.points += pts
	st.wins++
	if st.best == 0 || used < st.best {
		st.best = used
	}
	if st.lastWinDay == day-1 {
		st.streak++
	} else {
		st.streak = 1
	}
	st.lastWinDay = day
	stats[caller] = st
	return "correct! you won in " + strconv.Itoa(used) + " guesses (+" +
		strconv.Itoa(pts) + " points, streak " + strconv.Itoa(st.streak) + ")"
}

// pointsFor returns the points a win in `used` guesses earns:
// 100 for a first-guess win, minus 5 per extra guess, floor 10.
func pointsFor(used int) int {
	pts := 100 - 5*(used-1)
	if pts < 10 {
		pts = 10
	}
	return pts
}

// pushRecent records a guess event in today's feed, keeping only the
// most recent recentCap entries.
func pushRecent(caller address, n int, result string) {
	entry := "#" + strconv.Itoa(totalToday) + " " + short(caller) +
		" guessed " + strconv.Itoa(n) + " → " + result
	recent = append(recent, entry)
	if len(recent) > recentCap {
		recent = recent[len(recent)-recentCap:]
	}
}

// short abbreviates an address for display: g1abcd…wxyz.
func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// Owner returns the address that deployed the realm.
func Owner() address {
	return owner
}

// WhoAmI reports the caller's address. Debug helper for tests.
func WhoAmI(cur realm) string {
	return cur.Previous().Address().String()
}

// Day returns the current day number (0 before the first SetDay).
func Day() int64 {
	return day
}

// DayActive reports whether a day is open for guessing.
func DayActive() bool {
	return dayActive
}

// Attempts returns how many guesses the caller made today.
func Attempts(cur realm) int {
	return attempts[cur.Previous().Address()]
}

// TotalGuesses returns the total guesses made today (all players).
func TotalGuesses() int {
	return totalToday
}

// PlayersToday returns how many distinct players guessed today.
func PlayersToday() int {
	return len(attempts)
}

// WinnersToday returns how many players won today.
func WinnersToday() int {
	return len(winners)
}

// sortedWinners returns today's winners ranked by fewest guesses;
// ties keep win order (first win first).
func sortedWinners() []address {
	addrs := []address{}
	for _, a := range winOrder {
		addrs = append(addrs, a)
	}
	// Stable insertion sort by guesses used, ascending.
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0 && winners[addrs[j]] < winners[addrs[j-1]]; j-- {
			addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
		}
	}
	return addrs
}

// Leaderboard renders today's winners, fewest guesses first.
func Leaderboard() string {
	if len(winners) == 0 {
		return "No winners yet today."
	}
	s := ""
	for i, a := range sortedWinners() {
		s += strconv.Itoa(i+1) + ". " + a.String() + " — " +
			strconv.Itoa(winners[a]) + " guesses (+" +
			strconv.Itoa(pointsFor(winners[a])) + " points)\n"
	}
	return s
}

// sortedAllTime returns every player who has won at least once,
// ranked by points, then wins, then best (fewest-guesses) win.
func sortedAllTime() []address {
	addrs := []address{}
	for a, st := range stats {
		if st.wins > 0 {
			addrs = append(addrs, a)
		}
	}
	// Insertion sort; ranksAbove decides the order.
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0 && ranksAbove(addrs[j], addrs[j-1]); j-- {
			addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
		}
	}
	return addrs
}

// ranksAbove reports whether player a ranks above player b all-time.
func ranksAbove(a, b address) bool {
	sa, sb := stats[a], stats[b]
	if sa.points != sb.points {
		return sa.points > sb.points
	}
	if sa.wins != sb.wins {
		return sa.wins > sb.wins
	}
	return sa.best < sb.best
}

// AllTimeLeaderboard renders the all-time ranking by points.
func AllTimeLeaderboard() string {
	addrs := sortedAllTime()
	if len(addrs) == 0 {
		return "No wins recorded yet."
	}
	s := ""
	for i, a := range addrs {
		st := stats[a]
		s += strconv.Itoa(i+1) + ". " + a.String() + " — " +
			strconv.Itoa(st.points) + " points, " +
			strconv.Itoa(st.wins) + " wins, best " +
			strconv.Itoa(st.best) + ", streak " +
			strconv.Itoa(st.streak) + "\n"
	}
	return s
}

// StatsOf renders one player's all-time record.
func StatsOf(a address) string {
	st, ok := stats[a]
	if !ok {
		return a.String() + ": no games played yet"
	}
	best := "—"
	if st.best > 0 {
		best = strconv.Itoa(st.best)
	}
	return a.String() + ": " + strconv.Itoa(st.points) + " points, " +
		strconv.Itoa(st.wins) + " wins, best " + best +
		" guesses, streak " + strconv.Itoa(st.streak) + ", " +
		strconv.Itoa(st.totalGuesses) + " total guesses"
}

// MyStats renders the caller's all-time record.
func MyStats(cur realm) string {
	return StatsOf(cur.Previous().Address())
}

// RecentGuesses renders today's most recent guesses, newest first.
func RecentGuesses() string {
	if len(recent) == 0 {
		return "No guesses yet today."
	}
	s := ""
	for i := len(recent) - 1; i >= 0; i-- {
		s += recent[i] + "\n"
	}
	return s
}

// Render is called by gnoweb to display the realm in the browser.
func Render(path string) string {
	s := "# 🎲 GuessDaily\n\n"
	s += "A daily number-guessing game. Every day hides one secret " +
		"number between **1 and 100** — call `Guess(n)` and the realm " +
		"answers *too low*, *too high*, or *correct*.\n\n"

	if !dayActive {
		s += "## ⏳ Waiting for the next day\n\n"
		s += "No day is open right now. The owner starts each day with " +
			"`SetDay(day, secret)`; guessing opens as soon as the day " +
			"starts. Check back soon!\n\n"
	} else {
		s += "## Day " + strconv.FormatInt(day, 10) + " is live\n\n"
		s += "- Total guesses today: **" + strconv.Itoa(totalToday) + "**\n"
		s += "- Players today: **" + strconv.Itoa(len(attempts)) + "**\n"
		s += "- Winners today: **" + strconv.Itoa(len(winners)) + "**\n\n"

		s += "### 🏆 Today's winners\n\n"
		if len(winners) == 0 {
			s += "No winners yet today — be the first!\n\n"
		} else {
			s += "| Rank | Player | Guesses | Points |\n"
			s += "| --- | --- | --- | --- |\n"
			for i, a := range sortedWinners() {
				s += "| " + strconv.Itoa(i+1) + " | `" + short(a) +
					"` | " + strconv.Itoa(winners[a]) + " | +" +
					strconv.Itoa(pointsFor(winners[a])) + " |\n"
			}
			s += "\n"
		}

		s += "### 🕐 Recent guesses\n\n"
		if len(recent) == 0 {
			s += "No guesses yet today.\n\n"
		} else {
			for i := len(recent) - 1; i >= 0; i-- {
				s += "- " + recent[i] + "\n"
			}
			s += "\n"
		}
	}

	s += "## 🌟 All-time leaderboard\n\n"
	addrs := sortedAllTime()
	if len(addrs) == 0 {
		s += "No wins recorded yet.\n\n"
	} else {
		s += "| Rank | Player | Points | Wins | Best | Streak |\n"
		s += "| --- | --- | --- | --- | --- | --- |\n"
		for i, a := range addrs {
			st := stats[a]
			s += "| " + strconv.Itoa(i+1) + " | `" + short(a) +
				"` | " + strconv.Itoa(st.points) + " | " +
				strconv.Itoa(st.wins) + " | " + strconv.Itoa(st.best) +
				" | " + strconv.Itoa(st.streak) + " |\n"
		}
		s += "\n"
	}

	s += "## How scoring works\n\n"
	s += "Winning in k guesses earns **max(10, 100 − 5·(k−1)) points** " +
		"(100 for a first-guess win). Win on consecutive days to build " +
		"a **streak**. Check your record any time with `MyStats()`.\n"
	return s
}
