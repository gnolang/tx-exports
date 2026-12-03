package solvency

// Accrual tracks premiums that are earned linearly over each policy's life
// (SPEC §11.3), in O(1) per operation.
//
// Each policy contributes a rate r = floor(premium*AccrualScale/duration)
// (scaled ugnot per second). The pool keeps:
//
//	Rate     = Σ r of policies still accruing
//	Unearned = Σ r*(end - t), advanced lazily
//
// Callers MUST remove policies in expiry order (via an expiry index) by
// calling Expire(r, end) for every policy with end <= now BEFORE calling
// Advance(now); otherwise the decrement overshoots and is clamped at 0.
type Accrual struct {
	Unearned int64 // scaled by AccrualScale
	Rate     int64 // scaled ugnot per second
	Last     int64 // unix seconds of the last advance
}

// Advance moves the accrual clock to t (no-op if t is not later).
func (a *Accrual) Advance(t int64) {
	if t <= a.Last {
		return
	}
	if a.Rate > 0 {
		dec := MulDiv(a.Rate, t-a.Last, 1)
		if dec >= a.Unearned {
			a.Unearned = 0
		} else {
			a.Unearned -= dec
		}
	}
	a.Last = t
}

// Add starts accruing a premium over [start, end] and returns the policy's
// rate, which the caller must store to remove the policy later.
func (a *Accrual) Add(premium, start, end int64) int64 {
	if end <= start {
		panic("solvency: accrual end must be after start")
	}
	a.Advance(start)
	if a.Last < start {
		a.Last = start
	}
	r := MulDiv(premium, AccrualScale, end-start)
	a.Rate += r
	a.Unearned += MulDiv(r, end-start, 1)
	return r
}

// Expire removes a policy at its natural end (its unearned part is 0 there).
func (a *Accrual) Expire(r, end int64) {
	a.Advance(end)
	a.Rate -= r
	if a.Rate < 0 {
		a.Rate = 0
	}
}

// RemoveEarly removes a policy before its end at time t (claim, shrink to
// zero, settlement) and returns the unearned ugnot that left the accrual.
func (a *Accrual) RemoveEarly(r, end, t int64) int64 {
	a.Advance(t)
	left := int64(0)
	if end > t {
		left = MulDiv(r, end-t, 1)
	}
	if left > a.Unearned {
		left = a.Unearned
	}
	a.Unearned -= left
	a.Rate -= r
	if a.Rate < 0 {
		a.Rate = 0
	}
	return left / AccrualScale
}

// UnearnedUgnot is the unearned premium in ugnot as of the last advance.
func (a *Accrual) UnearnedUgnot() int64 {
	return a.Unearned / AccrualScale
}
