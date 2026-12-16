// Package tabpolicy is the pure decision engine behind Tabwarden.
//
// It answers one question: given a tab's policy, its current spending
// window and the facts about a request, may this spend go ahead, and if
// not, why not? It holds no state and moves no coins, so it can be tested
// exhaustively and reused by other realms.
//
// Windows are fixed (not sliding): a period of N seconds starts at the
// tab's anchor time and repeats every N seconds. A fixed window keeps the
// stored state to two integers per tab, at the cost of allowing up to two
// full caps across a window boundary. That trade-off is deliberate and
// documented in the README.
package tabpolicy

import "errors"

// Reason is the outcome of a check. OK means the spend is allowed.
type Reason string

const (
	OK                Reason = "ok"
	DenyFrozen        Reason = "frozen"
	DenyExpired       Reason = "expired"
	DenyPayee         Reason = "payee_not_allowed"
	DenyOverPeriodCap Reason = "over_period_cap"
	DenyNoFunds       Reason = "insufficient_vault_funds"
)

const (
	MinPeriodSeconds int64 = 60
	MaxPeriodSeconds int64 = 366 * 24 * 60 * 60
)

var (
	ErrCap    = errors.New("tabpolicy: period cap must be positive")
	ErrPeriod = errors.New("tabpolicy: period must be between 60 seconds and 366 days")
	ErrExpiry = errors.New("tabpolicy: expiry must be 0 (never) or in the future")
)

// Policy is what an owner grants a delegate.
type Policy struct {
	PeriodCap     int64 // most the delegate may spend per period, in ugnot
	PeriodSeconds int64 // period length
	ExpiresAt     int64 // unix seconds; 0 means the tab never expires
}

// Validate checks a policy at the time it is granted.
func (p Policy) Validate(now int64) error {
	if p.PeriodCap <= 0 {
		return ErrCap
	}
	if p.PeriodSeconds < MinPeriodSeconds || p.PeriodSeconds > MaxPeriodSeconds {
		return ErrPeriod
	}
	if p.ExpiresAt != 0 && p.ExpiresAt <= now {
		return ErrExpiry
	}
	return nil
}

// Expired reports whether the tab has expired at time now.
func (p Policy) Expired(now int64) bool {
	return p.ExpiresAt != 0 && now >= p.ExpiresAt
}

// Window is the spending recorded in the current period.
type Window struct {
	Start int64 // unix seconds when this period started
	Spent int64 // ugnot spent in this period
}

// WindowStart returns the start of the period containing now, for periods
// anchored at anchor. Times before the anchor fall in the first period.
func WindowStart(p Policy, anchor, now int64) int64 {
	if now <= anchor {
		return anchor
	}
	n := (now - anchor) / p.PeriodSeconds
	return anchor + n*p.PeriodSeconds
}

// Roll returns w moved forward to the period containing now. If a new
// period has begun, spending restarts at zero.
func Roll(p Policy, w Window, anchor, now int64) Window {
	start := WindowStart(p, anchor, now)
	if start != w.Start {
		return Window{Start: start, Spent: 0}
	}
	return w
}

// Remaining is how much of the period cap is left in w (never negative).
func Remaining(p Policy, w Window) int64 {
	if w.Spent >= p.PeriodCap {
		return 0
	}
	return p.PeriodCap - w.Spent
}

// Request carries the facts about one spend attempt. Amount must be
// positive; malformed requests are rejected by the caller, not here.
type Request struct {
	Now          int64
	Amount       int64
	PayeeAllowed bool
	Frozen       bool
	Available    int64 // vault balance available to this tab
}

// Check decides a request against a policy and an already-rolled window.
// Checks run in a fixed order, so the first failing rule is the reason
// recorded: frozen, expired, payee, period cap, funds.
func Check(p Policy, w Window, r Request) Reason {
	if r.Frozen {
		return DenyFrozen
	}
	if p.Expired(r.Now) {
		return DenyExpired
	}
	if !r.PayeeAllowed {
		return DenyPayee
	}
	// Written as a subtraction so a huge Amount cannot overflow.
	if r.Amount > Remaining(p, w) {
		return DenyOverPeriodCap
	}
	if r.Amount > r.Available {
		return DenyNoFunds
	}
	return OK
}

// Apply records an allowed spend in the window. It panics if the spend
// would break the cap, so a caller that skipped Check cannot corrupt state.
func Apply(p Policy, w Window, amount int64) Window {
	if amount <= 0 || amount > Remaining(p, w) {
		panic("tabpolicy: Apply would exceed the period cap")
	}
	return Window{Start: w.Start, Spent: w.Spent + amount}
}
