// Package allowance is the pure period math for per-agent spending limits; times are unix seconds.
// Windows are fixed and aligned to the first start, so a spender can use up to twice the cap across one boundary.
package allowance

import "errors"

var (
	ErrInvalidAmount = errors.New("allowance: amount must be positive")
	ErrInvalidPeriod = errors.New("allowance: period must be positive")
	ErrInvalidLimit  = errors.New("allowance: per-period limit must be positive")
	ErrOverTxCap     = errors.New("allowance: amount over per-transfer cap")
	ErrOverLimit     = errors.New("allowance: amount over per-period limit")
)

// Window is the spending state of one allowance.
type Window struct {
	Start int64
	Spent int64
}

func New(now int64) Window {
	return Window{Start: now}
}

// Roll moves w to the window containing now, resetting Spent; it never moves backwards.
func Roll(w Window, now, period int64) Window {
	if period <= 0 || now < w.Start || now-w.Start < period {
		return w
	}
	elapsed := (now - w.Start) / period
	return Window{Start: w.Start + elapsed*period, Spent: 0}
}

func End(w Window, now, period int64) int64 {
	return Roll(w, now, period).Start + period
}

func Remaining(w Window, now, period, perPeriod int64) int64 {
	w = Roll(w, now, period)
	if w.Spent >= perPeriod {
		return 0
	}
	return perPeriod - w.Spent
}

// Check returns the window after the spend without modifying w; perTxCap 0 means no cap.
func Check(w Window, now, period, perPeriod, perTxCap, amount int64) (Window, error) {
	if amount <= 0 {
		return w, ErrInvalidAmount
	}
	if period <= 0 {
		return w, ErrInvalidPeriod
	}
	if perPeriod <= 0 {
		return w, ErrInvalidLimit
	}
	if perTxCap > 0 && amount > perTxCap {
		return w, ErrOverTxCap
	}
	w = Roll(w, now, period)
	// perPeriod > 0 and amount > 0, so perPeriod-amount cannot overflow.
	if w.Spent > perPeriod-amount {
		return w, ErrOverLimit
	}
	w.Spent += amount
	return w, nil
}
