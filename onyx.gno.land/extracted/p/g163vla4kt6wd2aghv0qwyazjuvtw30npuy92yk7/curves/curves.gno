// Package curves provides deterministic, zero-float, overflow-safe vesting
// curve math and on-chain SVG chart rendering for Gno.land realms.
//
// Supported unlock shapes:
//   - ShapeLinear:      f(t) = t
//   - ShapeStepped:     f(t) = floor(t * steps) / steps
//   - ShapeBackloaded:  f(t) = t^2               (convex, accelerates near end)
//   - ShapeFrontloaded: f(t) = 1 - (1 - t)^2     (concave, faster early unlock)
//
// All calculations use exact 128-bit / 192-bit integer arithmetic via math/bits
// so any valid int64 amount and duration produces exact floor(ugnot) results
// with zero floating-point non-determinism and zero dust loss at completion.
package curves

import (
	"errors"
	"math/bits"
	"strings"
)

// Shape identifies a programmable unlock curve shape.
type Shape string

const (
	ShapeLinear      Shape = "linear"
	ShapeStepped     Shape = "stepped"
	ShapeBackloaded  Shape = "backloaded"
	ShapeFrontloaded Shape = "frontloaded"

	MinSteps int64 = 2
	MaxSteps int64 = 120
)

var (
	ErrInvalidTotal    = errors.New("curves: total amount must be positive")
	ErrInvalidTime     = errors.New("curves: end timestamp must be greater than start")
	ErrInvalidCliff    = errors.New("curves: cliff must be within [start, end]")
	ErrInvalidShape    = errors.New("curves: unknown curve shape (expected linear, stepped, backloaded, or frontloaded)")
	ErrInvalidSteps    = errors.New("curves: stepped curve requires steps between 2 and 120")
	ErrNegativeStart   = errors.New("curves: start timestamp cannot be negative")
)

// Schedule describes a deterministic token/coin unlock schedule.
type Schedule struct {
	Total int64 // total amount in smallest units (e.g. ugnot)
	Start int64 // unix timestamp in seconds
	Cliff int64 // unix timestamp in seconds (Start <= Cliff <= End; 0 normalized to Start)
	End   int64 // unix timestamp in seconds (End > Start)
	Shape Shape // unlock curve shape
	Steps int64 // number of equal tranches for ShapeStepped (2..120)
}

// ParseShape normalizes and validates a curve shape name.
func ParseShape(raw string) (Shape, error) {
	switch Shape(strings.ToLower(strings.TrimSpace(raw))) {
	case ShapeLinear:
		return ShapeLinear, nil
	case ShapeStepped:
		return ShapeStepped, nil
	case ShapeBackloaded:
		return ShapeBackloaded, nil
	case ShapeFrontloaded:
		return ShapeFrontloaded, nil
	default:
		return "", ErrInvalidShape
	}
}

// ShapeLabel returns a human-readable display label for a curve shape.
func ShapeLabel(shape Shape, steps int64) string {
	switch shape {
	case ShapeLinear:
		return "Linear"
	case ShapeStepped:
		if steps >= MinSteps {
			return "Stepped (" + itoa64(steps) + " tranches)"
		}
		return "Stepped"
	case ShapeBackloaded:
		return "Backloaded (t^2)"
	case ShapeFrontloaded:
		return "Frontloaded (1-(1-t)^2)"
	default:
		return string(shape)
	}
}

// NormalizedCliff returns the effective cliff timestamp clamped to Start when 0.
func (s Schedule) NormalizedCliff() int64 {
	if s.Cliff == 0 {
		return s.Start
	}
	return s.Cliff
}

// Validate checks all schedule invariants.
func (s Schedule) Validate() error {
	if s.Total <= 0 {
		return ErrInvalidTotal
	}
	if s.Start < 0 {
		return ErrNegativeStart
	}
	if s.End <= s.Start {
		return ErrInvalidTime
	}
	cliff := s.NormalizedCliff()
	if cliff < s.Start || cliff > s.End {
		return ErrInvalidCliff
	}
	if _, err := ParseShape(string(s.Shape)); err != nil {
		return err
	}
	if s.Shape == ShapeStepped {
		if s.Steps < MinSteps || s.Steps > MaxSteps {
			return ErrInvalidSteps
		}
	}
	return nil
}

// VestedAt returns the exact integer amount vested at unix timestamp `now`.
//
// Invariants for any valid schedule:
//   - now < Start                     => 0
//   - Cliff > Start && now < Cliff    => 0
//   - now >= End                      => Total
//   - Monotonically non-decreasing in now; always in [0, Total].
func (s Schedule) VestedAt(now int64) int64 {
	if s.Total <= 0 || s.End <= s.Start {
		return 0
	}
	if now <= s.Start {
		return 0
	}
	cliff := s.NormalizedCliff()
	if cliff > s.Start && now < cliff {
		return 0
	}
	if now >= s.End {
		return s.Total
	}

	elapsed := uint64(now - s.Start)
	duration := uint64(s.End - s.Start)
	total := uint64(s.Total)

	switch s.Shape {
	case ShapeLinear:
		return int64(mulDiv64(total, elapsed, duration))
	case ShapeStepped:
		steps := uint64(s.Steps)
		if steps < uint64(MinSteps) {
			steps = uint64(MinSteps)
		}
		completed := mulDiv64(steps, elapsed, duration)
		return int64(mulDiv64(total, completed, steps))
	case ShapeBackloaded:
		q, _ := mulQuadDiv(total, elapsed, duration)
		return int64(q)
	case ShapeFrontloaded:
		remElapsed := duration - elapsed
		q, remNonZero := mulQuadDiv(total, remElapsed, duration)
		if remNonZero {
			q++
		}
		if q >= total {
			return 0
		}
		return int64(total - q)
	default:
		return 0
	}
}

// ProgressBps returns vested progress in basis points [0, 10000] at `now`.
func (s Schedule) ProgressBps(now int64) int64 {
	if s.Total <= 0 {
		return 0
	}
	vested := s.VestedAt(now)
	if vested <= 0 {
		return 0
	}
	if vested >= s.Total {
		return 10000
	}
	return int64(mulDiv64(10000, uint64(vested), uint64(s.Total)))
}

// mulDiv64 computes floor(a * b / c) using 128-bit intermediate arithmetic.
// Precondition: 0 <= b <= c and c > 0 (guarantees hi < c so Div64 cannot overflow).
func mulDiv64(a, b, c uint64) uint64 {
	if a == 0 || b == 0 {
		return 0
	}
	if b >= c {
		return a
	}
	hi, lo := bits.Mul64(a, b)
	quo, _ := bits.Div64(hi, lo, c)
	return quo
}

// mulQuadDiv computes exact q = floor(total * num^2 / den^2) and reports
// whether the exact remainder is non-zero.
// Precondition: 0 <= num <= den and den > 0.
// Uses exact 192-bit by 128-bit restoring binary division — zero overflow for
// any uint64 total, num, and den.
func mulQuadDiv(total, num, den uint64) (uint64, bool) {
	if total == 0 || num == 0 {
		return 0, false
	}
	if num >= den {
		return total, false
	}

	// D = den^2 (128-bit: d1*2^64 + d0)
	d1, d0 := bits.Mul64(den, den)

	// E2 = num^2 (128-bit: e1*2^64 + e0)
	e1, e0 := bits.Mul64(num, num)

	// N = total * E2 (192-bit: n2*2^128 + n1*2^64 + n0)
	p1, n0 := bits.Mul64(total, e0)
	p2, m1 := bits.Mul64(total, e1)
	n1, c1 := bits.Add64(m1, p1, 0)
	n2 := p2 + c1

	// Since num < den => E2 < D => N < total * D < 2^64 * D,
	// we are guaranteed (n2, n1) < (d1, d0), so the quotient fits in 64 bits.
	var r2 uint64
	r1, r0 := n2, n1
	var q uint64

	for i := 63; i >= 0; i-- {
		bit := (n0 >> uint(i)) & 1
		r2 = (r2 << 1) | (r1 >> 63)
		r1 = (r1 << 1) | (r0 >> 63)
		r0 = (r0 << 1) | bit

		if r2 > 0 || r1 > d1 || (r1 == d1 && r0 >= d0) {
			var b1, b2 uint64
			r0, b1 = bits.Sub64(r0, d0, 0)
			r1, b2 = bits.Sub64(r1, d1, b1)
			r2 -= b2
			q |= uint64(1) << uint(i)
		}
	}

	remNonZero := r2 != 0 || r1 != 0 || r0 != 0
	return q, remNonZero
}

func itoa64(v int64) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	var u uint64
	if neg {
		u = uint64(-v)
	} else {
		u = uint64(v)
	}
	var buf [24]byte
	i := len(buf)
	for u > 0 {
		i--
		buf[i] = byte('0' + u%10)
		u /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
