package streak

import "errors"

const (
	secondsPerDay int64 = 86400
	minInt64      int64 = -9223372036854775808
	maxInt64      int64 = 9223372036854775807
)

// Tracker records check-ins by local day index.
type Tracker struct {
	startUnix int64
	startDay  int64
	tzOffset  int64
	days      map[int64]bool
	times     map[int64]int64
}

// DayIndex returns the UTC day index for a Unix timestamp.
func DayIndex(unix int64) int64 {
	return floorDiv(unix, secondsPerDay)
}

// NewTracker creates a tracker starting at startUnix, using tzOffset seconds
// to shift Unix timestamps into the tracker's local day boundaries.
func NewTracker(startUnix int64, tzOffset int64) *Tracker {
	return &Tracker{
		startUnix: startUnix,
		startDay:  localDayIndex(startUnix, tzOffset),
		tzOffset:  tzOffset,
		days:      make(map[int64]bool),
		times:     make(map[int64]int64),
	}
}

// CheckIn records a check-in once per local day. Check-ins before the pact
// start timestamp are rejected.
func (t *Tracker) CheckIn(unix int64) error {
	if t == nil {
		return errors.New("nil tracker")
	}
	if unix < t.startUnix {
		return errors.New("check-in before start")
	}

	day := t.day(unix)
	if day < t.startDay {
		return errors.New("check-in before start")
	}

	if t.days == nil {
		t.days = make(map[int64]bool)
	}
	if t.times == nil {
		t.times = make(map[int64]int64)
	}
	if t.days[day] {
		return errors.New("duplicate check-in")
	}

	t.days[day] = true
	t.times[day] = unix
	return nil
}

// HasCheckedIn reports whether the local day index was checked in.
func (t *Tracker) HasCheckedIn(day int64) bool {
	if t == nil || t.days == nil {
		return false
	}
	return t.days[day]
}

// CheckedInAt returns the Unix timestamp at which day was checked in.
func (t *Tracker) CheckedInAt(day int64) (int64, bool) {
	if t == nil || t.days == nil || !t.days[day] || t.times == nil {
		return 0, false
	}
	ts, ok := t.times[day]
	return ts, ok
}

// Current returns the current streak length. A streak is alive if it includes
// today or yesterday, so a missed current day does not immediately break it.
func (t *Tracker) Current(nowUnix int64) int {
	if t == nil || len(t.days) == 0 {
		return 0
	}

	today := t.day(nowUnix)
	anchor := today

	if !t.days[anchor] {
		if today == minInt64 {
			return 0
		}
		anchor = today - 1
		if !t.days[anchor] {
			return 0
		}
	}

	count := 0
	for {
		if !t.days[anchor] {
			break
		}
		count++
		if anchor == minInt64 {
			break
		}
		anchor--
	}
	return count
}

// Longest returns the longest consecutive run of check-ins currently recorded.
func (t *Tracker) Longest() int {
	if t == nil || len(t.days) == 0 {
		return 0
	}

	longest := 0
	for day := range t.days {
		if day != minInt64 && t.days[day-1] {
			continue
		}

		length := 0
		curDay := day
		for {
			if !t.days[curDay] {
				break
			}
			length++
			if curDay == maxInt64 {
				break
			}
			curDay++
		}
		if length > longest {
			longest = length
		}
	}
	return longest
}

// Total returns the number of currently recorded check-ins.
func (t *Tracker) Total() int {
	if t == nil {
		return 0
	}
	return len(t.days)
}

// Revoke removes a recorded check-in day, intended for dispute resolution.
func (t *Tracker) Revoke(day int64) error {
	if t == nil {
		return errors.New("nil tracker")
	}
	if t.days == nil || !t.days[day] {
		return errors.New("day not checked in")
	}
	delete(t.days, day)
	if t.times != nil {
		delete(t.times, day)
	}
	return nil
}

// MissedSince returns missed completed local days from startDay up to, but not
// including, the local day containing nowUnix. Days before the tracker's start
// day are ignored.
func (t *Tracker) MissedSince(startDay int64, nowUnix int64) []int64 {
	if t == nil {
		return nil
	}

	if startDay < t.startDay {
		startDay = t.startDay
	}

	today := t.day(nowUnix)
	if startDay >= today {
		return nil
	}

	var missed []int64
	for day := startDay; day < today; day++ {
		if !t.days[day] {
			missed = append(missed, day)
		}
	}
	return missed
}

func (t *Tracker) day(unix int64) int64 {
	return localDayIndex(unix, t.tzOffset)
}

func localDayIndex(unix int64, tzOffset int64) int64 {
	if tzOffset > 0 && unix > maxInt64-tzOffset {
		panic("timestamp overflow")
	}
	if tzOffset < 0 && unix < minInt64-tzOffset {
		panic("timestamp underflow")
	}
	return floorDiv(unix+tzOffset, secondsPerDay)
}

func floorDiv(a int64, b int64) int64 {
	q := a / b
	r := a % b
	if r != 0 && ((r < 0) != (b < 0)) {
		q--
	}
	return q
}
