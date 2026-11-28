// Package tavernstreak is Tavern Streak: a daily check-in habit tracker
// with a points ledger.
//
// One check-in per address per UTC day earns points: 10 base plus a
// streak bonus (see tavernkit). Points behave like a minimal GRC20-style
// token inside this realm: they can be transferred and approved for
// spending by others. The streak math lives in the reusable
// gno.land/p/.../tavernkit/v1 package so other projects can import it.
//
// Design notes:
//   - Crossing functions (CheckIn, Transfer, Approve, TransferFrom) are
//     thin wrappers: they resolve the caller and the current day, then
//     call testable internal helpers. That keeps the state machine fully
//     unit-testable without faking block time or payments.
//   - Render only ever echoes addresses (validated to [a-z0-9], g1...)
//     and numbers, never free-form user input.
package tavernstreak

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z40pc9vchsyjsueupe3m9e27q8efcv94t9m96m/tavernkit/v1"
)

// userState is everything the realm remembers about one address.
type userState struct {
	lastDay int64 // UTC day of the last check-in (0 = never)
	streak  int64 // current consecutive-day streak
	total   int64 // total check-ins ever
	points  int64 // spendable point balance
}

var (
	users         map[address]userState
	allowances    map[string]int64 // "owner/spender" -> amount
	totalSupply   int64
	totalCheckins int64
)

func init(cur realm) {
	users = make(map[address]userState)
	allowances = make(map[string]int64)
}

// CheckIn records today's check-in for the caller. It panics if the
// caller already checked in today. Returns the new streak and the points
// earned for this check-in.
func CheckIn(cur realm) (int64, int64) {
	caller := cur.Previous().Address()
	today := tavernkit.DayOf(time.Now().Unix())
	return checkInOnDay(caller, today)
}

// checkInOnDay is the testable core of CheckIn: same logic, but the day
// is an explicit argument instead of block time.
func checkInOnDay(caller address, today int64) (int64, int64) {
	u := users[caller]
	if u.lastDay == today {
		panic("already checked in today")
	}
	streak := tavernkit.StreakAfter(u.lastDay, today, u.streak)
	earned := tavernkit.PointsForStreak(streak)
	u.lastDay = today
	u.streak = streak
	u.total++
	u.points += earned
	users[caller] = u
	totalSupply += earned
	totalCheckins++
	return streak, earned
}

// StreakOf returns the current streak of an address (0 if never).
func StreakOf(addr address) int64 {
	return users[addr].streak
}

// CheckinsOf returns the total number of check-ins of an address.
func CheckinsOf(addr address) int64 {
	return users[addr].total
}

// LastDayOf returns the UTC day number of an address' last check-in.
func LastDayOf(addr address) int64 {
	return users[addr].lastDay
}

// TotalSupply returns all points ever minted by check-ins.
func TotalSupply() int64 {
	return totalSupply
}

// TotalCheckins returns the number of check-ins ever recorded.
func TotalCheckins() int64 {
	return totalCheckins
}

// BalanceOf returns the spendable point balance of an address.
func BalanceOf(addr address) int64 {
	return users[addr].points
}

// Allowance returns how many points spender may move on owner's behalf.
func Allowance(owner, spender address) int64 {
	return allowances[allowanceKey(owner, spender)]
}

// Transfer moves amount points from the caller to another address.
func Transfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	movePoints(from, to, amount)
}

// Approve lets spender move up to amount points on the caller's behalf.
func Approve(cur realm, spender address, amount int64) {
	owner := cur.Previous().Address()
	if amount < 0 {
		panic("amount must not be negative")
	}
	allowances[allowanceKey(owner, spender)] = amount
}

// TransferFrom moves amount points from one address to another, spending
// the caller's allowance.
func TransferFrom(cur realm, from, to address, amount int64) {
	spender := cur.Previous().Address()
	key := allowanceKey(from, spender)
	allowed := allowances[key]
	if amount > allowed {
		panic("allowance exceeded")
	}
	allowances[key] = allowed - amount
	movePoints(from, to, amount)
}

// movePoints is the shared transfer core used by Transfer/TransferFrom.
func movePoints(from, to address, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if from == to {
		panic("cannot transfer to self")
	}
	sender := users[from]
	if sender.points < amount {
		panic("insufficient balance")
	}
	receiver := users[to]
	sender.points -= amount
	receiver.points += amount
	users[from] = sender
	users[to] = receiver
}

func allowanceKey(owner, spender address) string {
	return string(owner) + "/" + string(spender)
}

// Leaderboard returns the top users by points as "rank. addr streak=X
// points=Y checkins=Z" lines, most points first. Limit is clamped to 1..50.
func Leaderboard(limit int) string {
	if limit < 1 {
		limit = 1
	}
	if limit > 50 {
		limit = 50
	}
	addrs := rankedAddrs()
	out := ""
	n := limit
	if len(addrs) < n {
		n = len(addrs)
	}
	for i := 0; i < n; i++ {
		u := users[addrs[i]]
		out += strconv.Itoa(i+1) + ". " + string(addrs[i]) +
			" streak=" + strconv.FormatInt(u.streak, 10) +
			" points=" + strconv.FormatInt(u.points, 10) +
			" checkins=" + strconv.FormatInt(u.total, 10) + "\n"
	}
	return out
}

// LeadersJSON returns the same ranking as JSON for frontends that read
// the realm over vm/qeval instead of scraping Render.
func LeadersJSON(limit int) string {
	if limit < 1 {
		limit = 1
	}
	if limit > 50 {
		limit = 50
	}
	addrs := rankedAddrs()
	n := limit
	if len(addrs) < n {
		n = len(addrs)
	}
	out := "["
	for i := 0; i < n; i++ {
		u := users[addrs[i]]
		if i > 0 {
			out += ","
		}
		out += "{\"addr\":" + strconv.Quote(string(addrs[i])) +
			",\"streak\":" + strconv.FormatInt(u.streak, 10) +
			",\"points\":" + strconv.FormatInt(u.points, 10) +
			",\"checkins\":" + strconv.FormatInt(u.total, 10) + "}"
	}
	return out + "]"
}

// UserJSON returns one user's stats as JSON.
func UserJSON(addr address) string {
	u := users[addr]
	return "{\"addr\":" + strconv.Quote(string(addr)) +
		",\"streak\":" + strconv.FormatInt(u.streak, 10) +
		",\"points\":" + strconv.FormatInt(u.points, 10) +
		",\"checkins\":" + strconv.FormatInt(u.total, 10) +
		",\"lastDay\":" + strconv.FormatInt(u.lastDay, 10) + "}"
}

// rankedAddrs lists addresses with at least one check-in, sorted by
// points desc, then streak desc, then address asc (fully deterministic).
func rankedAddrs() []address {
	addrs := []address{}
	for addr, u := range users {
		if u.total > 0 {
			addrs = append(addrs, addr)
		}
	}
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0 && userLess(addrs[j], addrs[j-1]); j-- {
			addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
		}
	}
	return addrs
}

// userLess reports whether a should rank before b.
func userLess(a, b address) bool {
	ua := users[a]
	ub := users[b]
	if ua.points != ub.points {
		return ua.points > ub.points
	}
	if ua.streak != ub.streak {
		return ua.streak > ub.streak
	}
	return a < b
}

// Render serves the realm as Markdown for gnoweb. Home shows the stats
// and leaderboard; /user/<g1...> shows one address.
func Render(path string) string {
	if path == "" {
		return "# Tavern Streak\n\n" +
			"Daily check-in, on-chain. One check-in per address per UTC day " +
			"earns 10 points plus a streak bonus.\n\n" +
			"Total check-ins: " + strconv.FormatInt(totalCheckins, 10) + "\n\n" +
			"Total points minted: " + strconv.FormatInt(totalSupply, 10) + "\n\n" +
			"## Leaderboard\n\n" + Leaderboard(10)
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "user" && isValidAddress(parts[1]) {
		addr := address(parts[1])
		u := users[addr]
		return "# " + parts[1] + "\n\n" +
			"Streak: " + strconv.FormatInt(u.streak, 10) + "\n\n" +
			"Points: " + strconv.FormatInt(u.points, 10) + "\n\n" +
			"Check-ins: " + strconv.FormatInt(u.total, 10) + "\n\n" +
			"Last check-in day: " + strconv.FormatInt(u.lastDay, 10) + "\n"
	}
	return "404\n"
}

// isValidAddress accepts only g1 addresses: "g1" + 36..42 lowercase
// alphanumeric chars. Render echoes the path segment, so anything else
// is rejected rather than rendered.
func isValidAddress(s string) bool {
	if len(s) < 38 || len(s) > 44 {
		return false
	}
	if s[0] != 'g' || s[1] != '1' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}
