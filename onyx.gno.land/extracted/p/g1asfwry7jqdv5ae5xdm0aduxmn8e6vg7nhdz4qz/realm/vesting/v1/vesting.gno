// Package vesting accounts for linear vesting and partial claims.
package vesting

import "math/bits"

type Schedule struct {
	total   int64
	start   int64
	cliff   int64
	end     int64
	claimed int64
}

// New creates a schedule in the asset's smallest unit. At the cliff, units
// accrued since start become vested. The three timestamps use the same clock.
func New(total, start, cliff, end int64) (Schedule, bool) {
	if total <= 0 || start < 0 || end <= start || cliff < start || cliff > end {
		return Schedule{}, false
	}
	return Schedule{total: total, start: start, cliff: cliff, end: end}, true
}

// Vested returns the total vested units, rounded down before the end.
func (s Schedule) Vested(now int64) int64 {
	if s.total == 0 || now < s.cliff {
		return 0
	}
	if now >= s.end {
		return s.total
	}
	hi, lo := bits.Mul64(uint64(s.total), uint64(now-s.start))
	units, _ := bits.Div64(hi, lo, uint64(s.end-s.start))
	return int64(units)
}

func (s Schedule) Available(now int64) int64 {
	vested := s.Vested(now)
	if vested <= s.claimed {
		return 0
	}
	return vested - s.claimed
}

// Claim returns the updated schedule. A consumer can save it with its transfer
// in one transaction after authenticating the beneficiary.
func (s Schedule) Claim(now, amount int64) (Schedule, bool) {
	if amount <= 0 || amount > s.Available(now) {
		return s, false
	}
	s.claimed += amount
	return s, true
}
