// Package policy holds Kinlock's anti-scam spending rules as pure logic.
//
// It has no state and moves no coins, so any wallet or vault realm can import
// it to apply the same rules: small amounts may be paid quickly up to a daily
// cap; anything larger waits through a cool-off and needs approvals from other
// members; governance changes wait longer; loosening the rules waits longest.
package policy

import (
	"errors"
	"time"
)

const (
	// Window is the length of the fast-path spending window.
	Window = 24 * time.Hour
	// MaxCoolOff bounds every duration so a typo cannot lock funds for years.
	MaxCoolOff = 30 * 24 * time.Hour
	// MinCheckTTL and MaxCheckTTL bound how long a "prove it's you" check lives.
	MinCheckTTL = time.Minute
	MaxCheckTTL = time.Hour
	// MaxApprovals bounds ApprovalsRequired.
	MaxApprovals = 20
)

var (
	ErrNegativeAmount    = errors.New("limits must not be negative")
	ErrCapBelowLimit     = errors.New("daily cap must be at least the small limit")
	ErrApprovals         = errors.New("approvals required must be between 1 and 20")
	ErrDurationRange     = errors.New("durations must be between 0 and 30 days")
	ErrGovBelowCoolOff   = errors.New("governance cool-off must be at least the withdraw cool-off")
	ErrAddrBelowGov      = errors.New("address-change cool-off must be at least the governance cool-off")
	ErrCheckTTL          = errors.New("check TTL must be between 1 and 60 minutes")
	ErrFreezeNonPositive = errors.New("freeze duration must be positive")
)

// Policy is the set of rules a circle enforces. Amounts are in ugnot.
type Policy struct {
	SmallLimit           int64         // max single fast-path payout
	DailyCap             int64         // max fast-path total per member per Window
	ApprovalsRequired    int           // approvals from other members for protected actions
	CoolOff              time.Duration // wait before a large withdrawal can execute
	GovCoolOff           time.Duration // wait before membership/policy changes
	AddressChangeCoolOff time.Duration // wait before a member's wallet can be replaced
	CheckTTL             time.Duration // lifetime of a "prove it's you" check
	FreezeDuration       time.Duration // how long a freeze lasts
}

// Default returns the recommended policy for real families.
func Default() Policy {
	return Policy{
		SmallLimit:           5_000_000,  // 5 GNOT
		DailyCap:             10_000_000, // 10 GNOT
		ApprovalsRequired:    1,
		CoolOff:              6 * time.Hour,
		GovCoolOff:           24 * time.Hour,
		AddressChangeCoolOff: 72 * time.Hour,
		CheckTTL:             10 * time.Minute,
		FreezeDuration:       24 * time.Hour,
	}
}

// Demo returns a policy with very short waits, for demos and testing.
func Demo() Policy {
	p := Default()
	p.CoolOff = 2 * time.Minute
	p.GovCoolOff = 3 * time.Minute
	p.AddressChangeCoolOff = 5 * time.Minute
	p.FreezeDuration = 10 * time.Minute
	return p
}

// Validate checks the static bounds of a policy.
func (p Policy) Validate() error {
	if p.SmallLimit < 0 || p.DailyCap < 0 {
		return ErrNegativeAmount
	}
	if p.DailyCap < p.SmallLimit {
		return ErrCapBelowLimit
	}
	if p.ApprovalsRequired < 1 || p.ApprovalsRequired > MaxApprovals {
		return ErrApprovals
	}
	for _, d := range []time.Duration{p.CoolOff, p.GovCoolOff, p.AddressChangeCoolOff} {
		if d < 0 || d > MaxCoolOff {
			return ErrDurationRange
		}
	}
	if p.GovCoolOff < p.CoolOff {
		return ErrGovBelowCoolOff
	}
	if p.AddressChangeCoolOff < p.GovCoolOff {
		return ErrAddrBelowGov
	}
	if p.CheckTTL < MinCheckTTL || p.CheckTTL > MaxCheckTTL {
		return ErrCheckTTL
	}
	if p.FreezeDuration <= 0 || p.FreezeDuration > MaxCoolOff {
		return ErrFreezeNonPositive
	}
	return nil
}

// EffectiveApprovals is the number of approvals actually required given how
// many active members could approve (everyone except the requester). A circle
// can never demand more approvals than it has other members.
func (p Policy) EffectiveApprovals(activeMembers int) int {
	others := activeMembers - 1
	if others < 0 {
		others = 0
	}
	if p.ApprovalsRequired < others {
		return p.ApprovalsRequired
	}
	return others
}

// SpentInWindow returns fast-path spending that still counts at now, given the
// start of the member's window and what was spent in it.
func SpentInWindow(windowStart time.Time, spent int64, now time.Time) int64 {
	if WindowExpired(windowStart, now) {
		return 0
	}
	return spent
}

// WindowExpired reports whether a spending window that began at start is over.
func WindowExpired(start, now time.Time) bool {
	return !now.Before(start.Add(Window))
}

// IsFastPath reports whether amount may be paid immediately, given what the
// member has already spent via the fast path in the current window.
func (p Policy) IsFastPath(spentInWindow, amount int64) bool {
	if amount <= 0 || amount > p.SmallLimit {
		return false
	}
	total, ok := SafeAdd(spentInWindow, amount)
	return ok && total <= p.DailyCap
}

// Loosens reports whether moving from old to next makes the circle easier to
// drain. Loosening changes deserve a longer wait than tightening ones.
func Loosens(old, next Policy) bool {
	return next.SmallLimit > old.SmallLimit ||
		next.DailyCap > old.DailyCap ||
		next.ApprovalsRequired < old.ApprovalsRequired ||
		next.CoolOff < old.CoolOff ||
		next.GovCoolOff < old.GovCoolOff ||
		next.AddressChangeCoolOff < old.AddressChangeCoolOff ||
		next.FreezeDuration < old.FreezeDuration
}

// ChangeCoolOff is how long a proposed policy change must wait.
func ChangeCoolOff(old, next Policy) time.Duration {
	if Loosens(old, next) {
		return old.AddressChangeCoolOff
	}
	return old.GovCoolOff
}

// SafeAdd adds two non-negative int64 values, reporting false on overflow.
func SafeAdd(a, b int64) (int64, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	s := a + b
	if s < a {
		return 0, false
	}
	return s, true
}
