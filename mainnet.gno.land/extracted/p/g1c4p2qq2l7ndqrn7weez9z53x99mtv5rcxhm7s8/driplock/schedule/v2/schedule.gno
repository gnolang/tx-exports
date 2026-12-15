// Package schedule (v2) is a vesting schedule with a choice of curve shape.
//
// It is pure math with no state, so any realm can import it to vest coins,
// GRC20 tokens, points or anything else measured in int64 units. It keeps the
// v1 behaviour (a linear curve, an optional cliff, optional steps) and adds
// three more shapes:
//
//	Linear    an even line from start to end
//	EaseIn    slow at first, fast at the end (share = t squared)
//	EaseOut   fast at first, slow at the end (share = 1 - (1-t) squared)
//	Tranches  your own list of unlock times and shares
//
// A schedule releases nothing before its cliff. At the cliff, everything that
// accrued since start unlocks at once, and the rest follows the curve until end:
//
//	s, err := schedule.NewShaped(1_000_000, start, start+30*day, start+365*day, 0, schedule.EaseIn)
//	vested := s.VestedAt(now)
//
// All times are Unix seconds. All results are exact integers, rounded down:
// the curves use 128-bit intermediate products, so a total near the int64
// limit over a 50-year schedule neither overflows nor loses a unit.
package schedule

import (
	"errors"
	"math/bits"
)

// MaxDuration caps end-start at 50 years. The cap keeps every product below
// in range: the square of 50 years in seconds is about 2.5e18, under the
// uint64 limit of about 1.8e19.
const MaxDuration int64 = 50 * 365 * 24 * 60 * 60

// MaxTranches caps the length of a tranche list.
const MaxTranches = 24

// Shape is the curve a schedule follows between start and end.
type Shape int

const (
	Linear Shape = iota
	EaseIn
	EaseOut
	Tranches
)

// String is the name used in calls and on pages.
func (s Shape) String() string {
	switch s {
	case Linear:
		return "linear"
	case EaseIn:
		return "ease-in"
	case EaseOut:
		return "ease-out"
	case Tranches:
		return "tranches"
	}
	return "unknown"
}

// ParseShape turns a name from a call into a Shape. "" means linear.
func ParseShape(name string) (Shape, error) {
	switch name {
	case "", "linear":
		return Linear, nil
	case "ease-in":
		return EaseIn, nil
	case "ease-out":
		return EaseOut, nil
	case "tranches":
		return Tranches, nil
	}
	return Linear, ErrBadShape
}

var (
	ErrNonPositiveTotal = errors.New("schedule: total must be positive")
	ErrNegativeTime     = errors.New("schedule: times must not be negative")
	ErrBadOrder         = errors.New("schedule: need start <= cliff <= end and start < end")
	ErrTooLong          = errors.New("schedule: end - start exceeds 50 years")
	ErrBadPeriod        = errors.New("schedule: period must be 0 (continuous) or between 1 and end - start")
	ErrBadShape         = errors.New("schedule: shape must be linear, ease-in, ease-out or tranches")
	ErrBadTranches      = errors.New("schedule: tranches need 1 to 24 entries, offsets rising and ending at the duration, shares positive and adding up to 10000")
	ErrShapePeriod      = errors.New("schedule: tranches cannot also use a step period")
)

// Schedule is an immutable vesting schedule.
type Schedule struct {
	total  int64
	start  int64
	cliff  int64
	end    int64
	period int64 // 0 = continuous
	shape  Shape
	// Tranches only: offsets[i] is a time after start, cum[i] the share
	// (in basis points of 10000) that has unlocked once that time is reached.
	offsets []int64
	cum     []int64
}

// New validates the inputs and returns a continuous linear schedule.
func New(total, start, cliff, end int64) (Schedule, error) {
	return NewShaped(total, start, cliff, end, 0, Linear)
}

// NewStepped returns a linear schedule that unlocks in steps of period seconds.
func NewStepped(total, start, cliff, end, period int64) (Schedule, error) {
	return NewShaped(total, start, cliff, end, period, Linear)
}

// NewShaped returns a schedule that follows shape. With period > 0 the curve
// is read only at whole steps: elapsed time is rounded down to the last
// completed step first, so a stepped ease-in unlocks the curve's value at
// each step. Use NewTranches for the Tranches shape.
func NewShaped(total, start, cliff, end, period int64, shape Shape) (Schedule, error) {
	if shape == Tranches {
		return Schedule{}, ErrBadTranches // needs a list: use NewTranches
	}
	if shape < Linear || shape > EaseOut {
		return Schedule{}, ErrBadShape
	}
	if err := check(total, start, cliff, end); err != nil {
		return Schedule{}, err
	}
	if period < 0 || period > end-start {
		return Schedule{}, ErrBadPeriod
	}
	return Schedule{total: total, start: start, cliff: cliff, end: end, period: period, shape: shape}, nil
}

// NewTranches returns a schedule that unlocks in the given tranches. offsets
// are seconds after start and must rise strictly, with the last one equal to
// end-start. shares are basis points (of 10000): what each tranche releases.
// They must be positive and add up to exactly 10000. A tranche releases
// floor(total * cumulativeShare / 10000), so the whole total is out by the end.
// The cliff still applies: nothing unlocks before it, and tranches due earlier
// unlock together at the cliff.
func NewTranches(total, start, cliff, end int64, offsets, shares []int64) (Schedule, error) {
	if err := check(total, start, cliff, end); err != nil {
		return Schedule{}, err
	}
	n := len(offsets)
	if n == 0 || n > MaxTranches || len(shares) != n {
		return Schedule{}, ErrBadTranches
	}
	offs := make([]int64, n)
	cum := make([]int64, n)
	var sum, prev int64
	for i := 0; i < n; i++ {
		if offsets[i] <= prev || shares[i] <= 0 {
			return Schedule{}, ErrBadTranches
		}
		prev = offsets[i]
		sum += shares[i]
		if sum > 10000 {
			return Schedule{}, ErrBadTranches
		}
		offs[i] = offsets[i]
		cum[i] = sum
	}
	if sum != 10000 || offs[n-1] != end-start {
		return Schedule{}, ErrBadTranches
	}
	return Schedule{total: total, start: start, cliff: cliff, end: end, shape: Tranches, offsets: offs, cum: cum}, nil
}

func check(total, start, cliff, end int64) error {
	if total <= 0 {
		return ErrNonPositiveTotal
	}
	if start < 0 {
		return ErrNegativeTime
	}
	if !(start <= cliff && cliff <= end && start < end) {
		return ErrBadOrder
	}
	if end-start > MaxDuration {
		return ErrTooLong
	}
	return nil
}

func (s Schedule) Total() int64 { return s.total }
func (s Schedule) Start() int64 { return s.start }
func (s Schedule) Cliff() int64 { return s.cliff }
func (s Schedule) End() int64   { return s.end }

// Period is the step length in seconds, or 0 for a continuous schedule.
func (s Schedule) Period() int64 { return s.period }

// Shape is the curve this schedule follows.
func (s Schedule) Shape() Shape { return s.shape }

// TrancheOffsets returns a copy of the tranche times (seconds after start),
// or nil for any other shape.
func (s Schedule) TrancheOffsets() []int64 { return append([]int64(nil), s.offsets...) }

// TrancheCumulative returns a copy of the cumulative share, in basis points,
// unlocked at each tranche time, or nil for any other shape.
func (s Schedule) TrancheCumulative() []int64 { return append([]int64(nil), s.cum...) }

// mulDiv returns floor(a*b/c) and whether a*b/c has a remainder. The product
// is held in 128 bits, so it never overflows. Callers keep a*b/c below 2^64.
func mulDiv(a, b, c uint64) (q uint64, inexact bool) {
	hi, lo := bits.Mul64(a, b)
	q, r := bits.Div64(hi, lo, c)
	return q, r != 0
}

// VestedAt returns how much of the total has vested at time t.
//
// Between cliff and end, with e the elapsed time (rounded down to a step when
// a period is set) and d = end-start:
//
//	Linear    floor(total * e / d)
//	EaseIn    floor(total * e^2 / d^2)
//	EaseOut   total - ceil(total * (d-e)^2 / d^2)
//	Tranches  floor(total * cumulativeShare / 10000) at the last tranche reached
//
// Every form is exact and never decreases as t grows. e*e and d*d stay below
// 2.5e18 because d is capped at 50 years, and the 128-bit product keeps
// total * e^2 exact for any int64 total.
func (s Schedule) VestedAt(t int64) int64 {
	if s.total <= 0 {
		return 0 // zero value, not built by a constructor
	}
	if t < s.cliff {
		return 0
	}
	if t >= s.end {
		return s.total
	}
	d := s.end - s.start
	e := t - s.start
	switch s.shape {
	case Tranches:
		var share int64
		for i, off := range s.offsets {
			if e >= off {
				share = s.cum[i]
			}
		}
		q, _ := mulDiv(uint64(s.total), uint64(share), 10000)
		return int64(q)
	case EaseIn:
		e = s.stepped(e)
		q, _ := mulDiv(uint64(s.total), uint64(e)*uint64(e), uint64(d)*uint64(d))
		return int64(q)
	case EaseOut:
		e = s.stepped(e)
		rest := uint64(d - e)
		q, inexact := mulDiv(uint64(s.total), rest*rest, uint64(d)*uint64(d))
		if inexact {
			q++ // ceil, so that vested = total - ceil(...) is rounded down
		}
		return s.total - int64(q)
	}
	e = s.stepped(e)
	q, r := s.total/d, s.total%d
	return q*e + (r*e)/d
}

// stepped rounds elapsed time down to the last completed step.
func (s Schedule) stepped(e int64) int64 {
	if s.period > 0 {
		return e - e%s.period
	}
	return e
}

// ReleasedBetween returns how much unlocks in the window (a, b].
// It is the building block for unlock calendars.
func (s Schedule) ReleasedBetween(a, b int64) int64 {
	if b <= a {
		return 0
	}
	return s.VestedAt(b) - s.VestedAt(a)
}

// NextUnlockAfter returns the first time after t at which the vested amount
// grows, or (0, false) if nothing more will unlock. VestedAt never decreases,
// so a binary search over (t, end] finds it in at most about 31 steps for
// any schedule up to MaxDuration, whatever its shape.
func (s Schedule) NextUnlockAfter(t int64) (int64, bool) {
	if s.total <= 0 || t >= s.end {
		return 0, false
	}
	v := s.VestedAt(t)
	lo, hi := t+1, s.end
	if lo < s.start {
		lo = s.start
	}
	for lo < hi {
		mid := lo + (hi-lo)/2
		if s.VestedAt(mid) > v {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo, true
}

// FullyVestedAt reports whether the whole total has vested at time t.
func (s Schedule) FullyVestedAt(t int64) bool {
	return t >= s.end
}
