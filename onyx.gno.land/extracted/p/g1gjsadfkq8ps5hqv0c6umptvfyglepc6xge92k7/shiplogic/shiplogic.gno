// Package shiplogic contains the pure, deterministic rules of ShipLog:
// day arithmetic, streak computation and the points system.
//
// It has no state and no chain dependencies: every function takes the
// relevant day numbers as input, which makes the rules fully unit-testable
// and reusable from any realm.
package shiplogic

import "time"

// SecondsPerDay is the number of seconds in a UTC day.
const SecondsPerDay int64 = 86400

// NoDay marks "no check-in yet" for a project's last check-in day.
const NoDay int64 = -1

// DayNumber converts a unix timestamp (seconds) into a UTC day number
// (whole days since the unix epoch).
func DayNumber(unixSec int64) int64 {
	return unixSec / SecondsPerDay
}

// Today returns the current UTC day number for the given time.
func Today(t time.Time) int64 {
	return DayNumber(t.Unix())
}

// FormatDay renders a day number as an ISO date, e.g. "2026-12-03".
func FormatDay(day int64) string {
	return time.Unix(day*SecondsPerDay, 0).UTC().Format("2006-01-02")
}

// ApplyCheckIn computes the streak after a check-in attempt.
//
//	lastDay:  day number of the previous accepted check-in, or NoDay.
//	streak:   streak value after that previous check-in.
//	day:      day number of the new check-in attempt.
//
// Returns the new streak and whether the attempt was a duplicate
// (same day as the previous check-in, or out of order). A duplicate
// never changes state: the caller must not record a log entry or
// award points for it.
//
// Rules:
//   - first check-in ever: streak becomes 1
//   - check-in on the day right after the last one: streak += 1
//   - check-in after a gap of 2+ days: streak resets to 1
//   - check-in on the same day (or an earlier day): duplicate, no change
func ApplyCheckIn(lastDay, streak, day int64) (newStreak int64, duplicate bool) {
	if lastDay == NoDay {
		return 1, false
	}
	switch {
	case day <= lastDay:
		return streak, true
	case day == lastDay+1:
		return streak + 1, false
	default: // day > lastDay+1: the chain is broken
		return 1, false
	}
}

// LiveStreak returns the streak as it should be displayed on `today`:
// a streak whose last check-in was 2+ days ago has already expired,
// even if nobody has checked in since to formally reset it.
func LiveStreak(lastDay, streak, today int64) int64 {
	if lastDay == NoDay {
		return 0
	}
	if today-lastDay > 1 {
		return 0
	}
	return streak
}

// Points rules.
//
// A check-in earns BaseCheckInPoints plus a streak bonus of
// BonusPerStreakDay per streak day beyond the first, capped at
// MaxStreakBonus. A kudos received earns KudosPoints.
const (
	BaseCheckInPoints int64 = 10
	BonusPerStreakDay int64 = 1
	MaxStreakBonus    int64 = 10
	KudosPoints       int64 = 5
)

// CheckInPoints returns the points earned by a check-in that resulted
// in the given streak. Streak 1 earns the base 10; every additional
// streak day adds 1, up to a total of 20 points per check-in.
func CheckInPoints(streak int64) int64 {
	if streak <= 1 {
		return BaseCheckInPoints
	}
	bonus := (streak - 1) * BonusPerStreakDay
	if bonus > MaxStreakBonus {
		bonus = MaxStreakBonus
	}
	return BaseCheckInPoints + bonus
}
