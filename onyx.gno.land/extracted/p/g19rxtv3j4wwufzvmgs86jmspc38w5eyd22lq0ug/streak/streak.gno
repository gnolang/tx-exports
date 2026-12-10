// Package streak provides a pure, reusable windowed check-in streak tracker
// and deterministic Markdown progress/heatmap renderers for Gno.land realms.
package streak

import "errors"

// Status represents the lifecycle state of a streak tracker.
type Status string

const (
	StatusActive    Status = "active"
	StatusCompleted Status = "completed"
	StatusExpired   Status = "expired"
)

const (
	MinTargetCount = 1
	MaxTargetCount = 365
	MinWindowSecs  = 60
	MaxDefaultCD   = 6 * 3600 // 6 hours cap for DefaultCooldownSecs
)

var (
	ErrInvalidTarget    = errors.New("target count must be between 1 and 365")
	ErrInvalidWindow    = errors.New("window seconds must be at least 60")
	ErrInvalidCooldown  = errors.New("cooldown seconds must be >= 0 and < window seconds")
	ErrInvalidTimestamp = errors.New("timestamp must be positive")
	ErrAlreadyCompleted = errors.New("streak already completed")
	ErrAlreadyExpired   = errors.New("streak already expired")
	ErrWindowExpired    = errors.New("check-in window expired")
	ErrNotExpiredYet    = errors.New("check-in window has not expired yet")
	ErrCooldownActive   = errors.New("cooldown active: wait before next check-in")
	ErrTimestampRewind  = errors.New("check-in timestamp cannot precede creation or previous check-in")
	ErrCannotExpireDone = errors.New("cannot expire completed streak")
)

// Tracker tracks consecutive windowed check-ins toward a target streak.
type Tracker struct {
	WindowSecs      int64
	CooldownSecs    int64
	TargetCount     int
	Count           int
	BestStreak      int
	CreatedAtUnix   int64
	LastCheckInUnix int64
	CompletedAtUnix int64
	CheckInTimes    []int64
	Status          Status
}

// DefaultCooldownSecs computes a balanced anti-spam cooldown (25% of window,
// capped at 6 hours) so consecutive check-ins cannot be batched in one block
// while still giving humans generous flexibility across time zones.
func DefaultCooldownSecs(windowSecs int64) int64 {
	if windowSecs < 4 {
		return 0
	}
	cd := windowSecs / 4
	if cd > MaxDefaultCD {
		return MaxDefaultCD
	}
	return cd
}

// NewTracker validates parameters and returns a new active Tracker.
func NewTracker(targetCount int, windowSecs int64, cooldownSecs int64, nowUnix int64) (*Tracker, error) {
	if targetCount < MinTargetCount || targetCount > MaxTargetCount {
		return nil, ErrInvalidTarget
	}
	if windowSecs < MinWindowSecs {
		return nil, ErrInvalidWindow
	}
	if cooldownSecs < 0 || cooldownSecs >= windowSecs {
		return nil, ErrInvalidCooldown
	}
	if nowUnix <= 0 {
		return nil, ErrInvalidTimestamp
	}

	return &Tracker{
		WindowSecs:    windowSecs,
		CooldownSecs:  cooldownSecs,
		TargetCount:   targetCount,
		CreatedAtUnix: nowUnix,
		CheckInTimes:  make([]int64, 0, targetCount),
		Status:        StatusActive,
	}, nil
}

// AnchorUnix returns the reference timestamp for the current check-in window:
// CreatedAtUnix before the first check-in, or LastCheckInUnix afterward.
func (t *Tracker) AnchorUnix() int64 {
	if t.LastCheckInUnix > 0 {
		return t.LastCheckInUnix
	}
	return t.CreatedAtUnix
}

// DeadlineUnix returns the unix timestamp by which the next check-in must occur.
func (t *Tracker) DeadlineUnix() int64 {
	return t.AnchorUnix() + t.WindowSecs
}

// NextAllowedCheckInUnix returns the earliest unix timestamp for the next check-in.
// The very first check-in is allowed immediately upon creation.
func (t *Tracker) NextAllowedCheckInUnix() int64 {
	if t.LastCheckInUnix == 0 {
		return t.CreatedAtUnix
	}
	return t.LastCheckInUnix + t.CooldownSecs
}

// RemainingSecs returns the seconds left before the current window expires.
// Returns 0 if the tracker is no longer active or the deadline has passed.
func (t *Tracker) RemainingSecs(nowUnix int64) int64 {
	if t.Status != StatusActive {
		return 0
	}
	rem := t.DeadlineUnix() - nowUnix
	if rem < 0 {
		return 0
	}
	return rem
}

// CooldownRemainingSecs returns the seconds left before the next check-in is permitted.
// Returns 0 if no cooldown is currently active.
func (t *Tracker) CooldownRemainingSecs(nowUnix int64) int64 {
	if t.Status != StatusActive || t.LastCheckInUnix == 0 {
		return 0
	}
	rem := t.NextAllowedCheckInUnix() - nowUnix
	if rem < 0 {
		return 0
	}
	return rem
}

// IsExpired reports whether the tracker is explicitly marked expired or has
// passed its current check-in deadline without completing.
func (t *Tracker) IsExpired(nowUnix int64) bool {
	if t.Status == StatusExpired {
		return true
	}
	if t.Status == StatusCompleted {
		return false
	}
	return nowUnix > t.DeadlineUnix()
}

// EffectiveStatus computes the live status at nowUnix without mutating state.
func (t *Tracker) EffectiveStatus(nowUnix int64) Status {
	if t.Status == StatusActive && t.IsExpired(nowUnix) {
		return StatusExpired
	}
	return t.Status
}

// CanCheckIn validates whether a check-in at nowUnix is permitted.
func (t *Tracker) CanCheckIn(nowUnix int64) error {
	if t.Status == StatusCompleted {
		return ErrAlreadyCompleted
	}
	if t.Status == StatusExpired {
		return ErrAlreadyExpired
	}
	if nowUnix < t.CreatedAtUnix {
		return ErrTimestampRewind
	}
	if t.LastCheckInUnix > 0 && nowUnix < t.LastCheckInUnix {
		return ErrTimestampRewind
	}
	if t.IsExpired(nowUnix) {
		return ErrWindowExpired
	}
	if t.LastCheckInUnix > 0 && nowUnix < t.LastCheckInUnix+t.CooldownSecs {
		return ErrCooldownActive
	}
	return nil
}

// RecordCheckIn validates and records a check-in at nowUnix.
// If validation fails, the tracker is left completely unchanged.
func (t *Tracker) RecordCheckIn(nowUnix int64) error {
	if err := t.CanCheckIn(nowUnix); err != nil {
		return err
	}

	t.Count++
	if t.Count > t.BestStreak {
		t.BestStreak = t.Count
	}
	t.LastCheckInUnix = nowUnix
	t.CheckInTimes = append(t.CheckInTimes, nowUnix)

	if t.Count >= t.TargetCount {
		t.Status = StatusCompleted
		t.CompletedAtUnix = nowUnix
	}
	return nil
}

// MarkExpired transitions an active tracker whose deadline has lapsed to StatusExpired.
func (t *Tracker) MarkExpired(nowUnix int64) error {
	if t.Status == StatusCompleted {
		return ErrCannotExpireDone
	}
	if t.Status == StatusExpired {
		return ErrAlreadyExpired
	}
	if !t.IsExpired(nowUnix) {
		return ErrNotExpiredYet
	}
	t.Status = StatusExpired
	return nil
}

// ProgressPercent returns integer completion percentage in [0, 100].
func (t *Tracker) ProgressPercent() int {
	if t.TargetCount <= 0 {
		return 0
	}
	if t.Count <= 0 {
		return 0
	}
	if t.Count >= t.TargetCount {
		return 100
	}
	return (t.Count * 100) / t.TargetCount
}
