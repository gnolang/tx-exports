// Package vesting is the pure math behind Trickle streams: linear unlock
// with an optional cliff, measured in block height. It holds no state and
// uses integer math only, so every unit that goes in comes out exactly once.
package vesting

// MaxDuration bounds a schedule so intermediate products cannot overflow int64.
const MaxDuration int64 = 1 << 30

// Error is a constant-friendly error type, so this package needs no imports.
type Error string

func (e Error) Error() string { return string(e) }

const (
	ErrBadTotal    = Error("vesting: total must be positive")
	ErrBadStart    = Error("vesting: start must be non-negative")
	ErrBadDuration = Error("vesting: duration must be between 1 and MaxDuration")
	ErrBadCliff    = Error("vesting: cliff must be between 0 and duration")
)

// Schedule describes one linear unlock. Nothing unlocks before Start+Cliff;
// at that height everything accrued since Start unlocks at once, then the
// rest unlocks block by block until Start+Duration.
type Schedule struct {
	Total    int64
	Start    int64
	Cliff    int64
	Duration int64
}

// NewSchedule validates and builds a Schedule.
func NewSchedule(total, start, cliff, duration int64) (Schedule, error) {
	if total <= 0 {
		return Schedule{}, ErrBadTotal
	}
	if start < 0 {
		return Schedule{}, ErrBadStart
	}
	if duration < 1 || duration > MaxDuration {
		return Schedule{}, ErrBadDuration
	}
	if cliff < 0 || cliff > duration {
		return Schedule{}, ErrBadCliff
	}
	return Schedule{Total: total, Start: start, Cliff: cliff, Duration: duration}, nil
}

// Vested returns how much has unlocked by the given height. It never
// decreases as height grows and never exceeds Total.
func (s Schedule) Vested(height int64) int64 {
	if height < s.Start+s.Cliff {
		return 0
	}
	elapsed := height - s.Start
	if elapsed >= s.Duration {
		return s.Total
	}
	// total*elapsed/duration without overflow: split total = q*duration + r.
	q := s.Total / s.Duration
	r := s.Total % s.Duration
	return q*elapsed + r*elapsed/s.Duration
}

// Claimable is what the recipient can withdraw now, given what they already took.
func (s Schedule) Claimable(height, claimed int64) int64 {
	c := s.Vested(height) - claimed
	if c < 0 {
		return 0
	}
	return c
}

// Split divides the stream if it is cancelled at height. The recipient gets
// the vested-but-unclaimed part, the sender gets the unvested part, and
// claimed + toRecipient + toSender always equals Total.
func (s Schedule) Split(height, claimed int64) (toRecipient, toSender int64) {
	vested := s.Vested(height)
	toRecipient = vested - claimed
	if toRecipient < 0 {
		toRecipient = 0
	}
	toSender = s.Total - vested
	return toRecipient, toSender
}
