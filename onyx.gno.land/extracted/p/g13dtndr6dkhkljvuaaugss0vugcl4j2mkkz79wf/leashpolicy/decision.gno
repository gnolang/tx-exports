package leashpolicy

import "time"

type Reason string

const (
	ReasonOK                  Reason = "ok"
	ReasonInvalidAmount       Reason = "invalid_amount"
	ReasonExpired             Reason = "expired"
	ReasonPayeeNotAllowed     Reason = "payee_not_allowed"
	ReasonOverTxCap           Reason = "over_tx_cap"
	ReasonTooManyTx           Reason = "too_many_tx"
	ReasonWindowExhausted     Reason = "window_exhausted"
	ReasonInsufficientBalance Reason = "insufficient_balance"
)

// CountsTowardTrip: benign outcomes (running out of money, expiry) never trip the breaker.
func CountsTowardTrip(r Reason) bool {
	switch r {
	case ReasonInvalidAmount, ReasonPayeeNotAllowed, ReasonOverTxCap, ReasonTooManyTx, ReasonWindowExhausted:
		return true
	}
	return false
}

type Request struct {
	Amount       int64
	PayeeAllowed bool // computed by the realm from its allowlist
	Balance      int64
	Now          time.Time
}

type Decision struct {
	OK     bool
	Reason Reason
}

// WindowUsage sums successful spends in the sliding window (now-Window, now].
func WindowUsage(p Policy, recent []SpendRecord, now time.Time) (int64, int) {
	cutoff := now.Add(-p.Window)
	var spent int64
	count := 0
	for _, s := range recent {
		if s.At.After(cutoff) && !s.At.After(now) {
			spent += s.Amount
			count++
		}
	}
	return spent, count
}

// Evaluate is pure: same inputs -> same Decision. Check order is part of the spec.
func Evaluate(p Policy, recent []SpendRecord, req Request) Decision {
	if req.Amount <= 0 {
		return Decision{false, ReasonInvalidAmount}
	}
	if !req.Now.Before(p.Expires) {
		return Decision{false, ReasonExpired}
	}
	if !req.PayeeAllowed {
		return Decision{false, ReasonPayeeNotAllowed}
	}
	if req.Amount > p.PerTxCap {
		return Decision{false, ReasonOverTxCap}
	}
	spent, count := WindowUsage(p, recent, req.Now)
	if count >= p.MaxTxPerWindow {
		return Decision{false, ReasonTooManyTx}
	}
	if req.Amount > p.WindowCap-spent { // overflow-safe form
		return Decision{false, ReasonWindowExhausted}
	}
	if req.Amount > req.Balance {
		return Decision{false, ReasonInsufficientBalance}
	}
	return Decision{true, ReasonOK}
}

// DenialsInWindow counts trip-eligible denials in (now-Window, now].
func DenialsInWindow(p Policy, denials []time.Time, now time.Time) int {
	cutoff := now.Add(-p.Window)
	n := 0
	for _, d := range denials {
		if d.After(cutoff) && !d.After(now) {
			n++
		}
	}
	return n
}

func ShouldTrip(p Policy, denials []time.Time, now time.Time) bool {
	return DenialsInWindow(p, denials, now) >= p.TripAfter
}
