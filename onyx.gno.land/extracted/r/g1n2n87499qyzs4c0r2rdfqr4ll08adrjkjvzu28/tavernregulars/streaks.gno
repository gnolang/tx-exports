// Package streaks holds the pure day/streak mathematics for Tavern
// Regulars. Every function here is deterministic and side-effect free:
// it takes explicit day numbers (days since the Unix epoch, UTC) so the
// rules can be unit-tested without a chain clock.
package tavernregulars

// SecondsPerDay is the length of one UTC day in seconds.
const SecondsPerDay = 86400

// DaysPerSeason is the length of one tavern "round" (season) in days.
const DaysPerSeason = 7

// DayNumber converts a Unix timestamp (seconds) to a UTC day number.
func DayNumber(unix int64) int64 {
	return unix / SecondsPerDay
}

// SeasonOf returns the season ("round") a day belongs to.
func SeasonOf(day int64) int64 {
	return day / DaysPerSeason
}

// NextStreak computes the streak after a check-in on `today` for a
// regular whose previous check-in was on `lastDay` with streak `streak`.
// It returns ok=false when the regular already checked in today.
// A check-in exactly one day after the last one extends the streak;
// any longer gap resets it to 1. A first-ever check-in (lastDay < 0)
// starts a streak of 1.
func NextStreak(lastDay, streak, today int64) (next int64, ok bool) {
	if lastDay == today {
		return streak, false
	}
	if lastDay == today-1 {
		return streak + 1, true
	}
	return 1, true
}

// LiveStreak returns the streak that is still alive on `today`: the
// stored streak if the regular checked in today or yesterday, else 0.
func LiveStreak(lastDay, streak, today int64) int64 {
	if today-lastDay > 1 {
		return 0
	}
	return streak
}

// BadgeFor returns the tavern title earned by a live streak.
func BadgeFor(streak int64) string {
	switch {
	case streak >= 30:
		return "Tavern Legend"
	case streak >= 14:
		return "Regular"
	case streak >= 7:
		return "Familiar Face"
	case streak >= 3:
		return "New Face"
	default:
		return "First Pint"
	}
}

// BadgeEmoji returns a small marker for a live streak.
func BadgeEmoji(streak int64) string {
	switch {
	case streak >= 30:
		return "👑"
	case streak >= 14:
		return "🍺"
	case streak >= 7:
		return "🪑"
	case streak >= 3:
		return "👋"
	default:
		return "🍻"
	}
}

// rankKey is the sortable summary of one regular used for leaderboards.
type rankKey struct {
	live   int64 // live streak today
	total  int64 // lifetime check-ins
	joined int64 // day the regular first checked in
}

// rankLess reports whether a ranks above b: higher live streak first,
// then more lifetime check-ins, then earlier join day.
func rankLess(a, b rankKey) bool {
	if a.live != b.live {
		return a.live > b.live
	}
	if a.total != b.total {
		return a.total > b.total
	}
	return a.joined < b.joined
}
