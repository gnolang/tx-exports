// Package tavernkit is a small, stateless helper library for daily
// check-in streaks. It owns no state: any realm can import it, so it is
// the reusable piece other projects can build on (for example a bounty
// board that rewards streak points, or a game that gates entry on a
// minimum streak).
package tavernkit

const (
	// SecondsPerDay is the length of one UTC day.
	SecondsPerDay = int64(86400)
	// BasePoints is what a single check-in earns before any bonus.
	BasePoints = int64(10)
	// StreakBonusPerDay is the extra points per day of streak, capped.
	StreakBonusPerDay = int64(2)
	// MaxStreakBonus caps the streak bonus so long streaks stay sane.
	MaxStreakBonus = int64(20)
)

// DayOf returns the UTC day number for a unix timestamp.
func DayOf(unix int64) int64 {
	return unix / SecondsPerDay
}

// StreakAfter computes the new streak given the last check-in day, today,
// and the current streak. Same day keeps the streak, the next day grows
// it by one, any gap resets it to one.
func StreakAfter(lastDay, today, streak int64) int64 {
	if lastDay == today {
		return streak
	}
	if today == lastDay+1 {
		return streak + 1
	}
	return 1
}

// PointsForStreak returns the points earned for checking in with the
// given (new) streak: base points plus a capped per-day bonus.
func PointsForStreak(streak int64) int64 {
	bonus := (streak - 1) * StreakBonusPerDay
	if bonus > MaxStreakBonus {
		bonus = MaxStreakBonus
	}
	if bonus < 0 {
		bonus = 0
	}
	return BasePoints + bonus
}
