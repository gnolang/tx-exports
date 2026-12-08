// Package dailygrind is the Daily Grind realm: an on-chain daily
// check-in streak tracker for the Gnome Tavern Hackathon
// (DoraHacks x Gno.land).
//
// One check-in per address per UTC day. Consecutive days build a
// streak; missing a day breaks it. All state lives in this realm and
// the leaderboard is rendered from chain state by Render — there is
// no server, no database, and no way to backdate a check-in: a
// check-in is stamped with the day of the block that carries it.
package dailygrind

import (
	"chain"
	"strconv"
	"time"
)

// Record is one grinder's streak history.
type Record struct {
	Address       address
	CurrentStreak int   // streak as of LastDay (see effectiveStreak)
	LongestStreak int   // best streak ever
	TotalCheckIns int   // lifetime check-ins
	LastDay       int64 // day number of the most recent check-in
	FirstDay      int64 // day number of the first ever check-in
}

var records []*Record // insertion order = join order

// todayNumber is the current UTC day as a day number (days since the
// Unix epoch), derived from the deterministic block time.
func todayNumber() int64 {
	return time.Now().UTC().Unix() / 86400
}

// streakFor decides what a check-in on `today` does to a record with
// the given last check-in day and current streak. already is true
// when a check-in already exists for today. Pure function of its
// inputs, so every case is unit-testable without moving chain time.
func streakFor(lastDay int64, currentStreak int, today int64) (newStreak int, already bool) {
	switch {
	case lastDay == today:
		return currentStreak, true
	case lastDay == today-1:
		return currentStreak + 1, false
	default:
		return 1, false
	}
}

// effectiveStreak is the streak that is actually alive on `today`:
// a stored streak only counts if the last check-in was today or
// yesterday. After that it has expired, even though no transaction
// has written the fact yet.
func effectiveStreak(r *Record, today int64) int {
	if today-r.LastDay > 1 {
		return 0
	}
	return r.CurrentStreak
}

func findRecord(addr address) *Record {
	for _, r := range records {
		if r.Address == addr {
			return r
		}
	}
	return nil
}

// --- internal logic (caller and day passed explicitly, for tests) ---

func checkIn(caller address, today int64) int {
	r := findRecord(caller)
	if r == nil {
		r = &Record{
			Address:       caller,
			CurrentStreak: 1,
			LongestStreak: 1,
			TotalCheckIns: 1,
			LastDay:       today,
			FirstDay:      today,
		}
		records = append(records, r)
		chain.Emit("CheckIn", "address", caller.String(), "streak", "1")
		return 1
	}
	newStreak, already := streakFor(r.LastDay, r.CurrentStreak, today)
	if already {
		panic("already checked in today")
	}
	r.CurrentStreak = newStreak
	if newStreak > r.LongestStreak {
		r.LongestStreak = newStreak
	}
	r.TotalCheckIns++
	r.LastDay = today
	chain.Emit("CheckIn", "address", caller.String(), "streak", strconv.Itoa(newStreak))
	return newStreak
}

// --- public realm functions (cross) ---

// CheckIn records today's check-in for the caller and returns the
// caller's new current streak. One check-in per address per UTC day;
// a second one on the same day panics.
func CheckIn(cur realm) int {
	return checkIn(cur.Previous().Address(), todayNumber())
}

// --- read-only getters ---

// GetRecord returns a one-line summary of one address's record, or
// an empty string if the address has never checked in.
func GetRecord(addr address) string {
	r := findRecord(addr)
	if r == nil {
		return ""
	}
	return r.Address.String() +
		" streak=" + strconv.Itoa(effectiveStreak(r, todayNumber())) +
		" longest=" + strconv.Itoa(r.LongestStreak) +
		" total=" + strconv.Itoa(r.TotalCheckIns) +
		" lastDay=" + strconv.FormatInt(r.LastDay, 10)
}

// GetCounts returns the number of grinders and the total number of
// check-ins across all grinders, derived from the records.
func GetCounts() (grinders, totalCheckIns int) {
	for _, r := range records {
		grinders++
		totalCheckIns += r.TotalCheckIns
	}
	return
}
