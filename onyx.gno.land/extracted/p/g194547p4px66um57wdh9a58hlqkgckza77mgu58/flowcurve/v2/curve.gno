// Package flowcurve provides deterministic, integer-only token streaming and
// vesting curve mathematics for Gno.land realms.
//
// All calculations use overflow-safe 128-bit MulDiv arithmetic with zero
// floating-point operations, guaranteeing consensus determinism and exact
// conservation of funds across Linear, Cliff+Linear, Milestone-Tranche, and
// Convex Exponential schedules.
package flowcurve

import (
	"errors"
	"math"
	"math/bits"
	"strings"
)

// CurveKind identifies the vesting / streaming schedule shape.
type CurveKind uint8

const (
	// CurveLinear unlocks tokens continuously at a constant rate from Start to End.
	CurveLinear CurveKind = iota
	// CurveCliffLinear unlocks nothing before Cliff, then unlocks either a
	// proportional catch-up (when CliffAmount == 0) or an explicit CliffAmount,
	// followed by linear streaming through End.
	CurveCliffLinear
	// CurveTranche unlocks discrete amounts at scheduled timestamps, optionally
	// gated by explicit on-chain milestone approval.
	CurveTranche
	// CurveExponential unlocks tokens along a convex power curve:
	//   V(t) = Deposit * ((t - Start) / (End - Start))^Power
	// for integer Power in {2, 3, 4}, ideal for back-loaded contributor retention.
	CurveExponential
)

// String returns the human-readable name of a CurveKind.
func (k CurveKind) String() string {
	switch k {
	case CurveLinear:
		return "Linear"
	case CurveCliffLinear:
		return "Cliff+Linear"
	case CurveTranche:
		return "Milestone Tranche"
	case CurveExponential:
		return "Exponential"
	default:
		return "Unknown"
	}
}

const (
	// fpScale is the 9-decimal fixed-point denominator used for exponential curves.
	fpScale int64 = 1_000_000_000
	// MaxTranches bounds tranche count per stream to prevent gas/state bloat.
	MaxTranches = 64
	// secondsPerYear is the 365-day standard denominator for annual NPV discounting.
	secondsPerYear int64 = 365 * 86400
	// npvBpsScale is 100% in basis points (10,000 bps).
	npvBpsScale int64 = 10_000
)

// NPVQuote represents the deterministic integer Net Present Value of a stream's
// remaining cashflows at a given annual discount rate (discountBps, e.g. 1000 = 10% APR).
type NPVQuote struct {
	RemainingLocked int64 // Total remaining locked tokens in custody
	ClaimableNow    int64 // Immediately withdrawable (0% time haircut)
	FutureCashflow  int64 // Unvested future cashflows (RemainingLocked - ClaimableNow)
	FutureNPV       int64 // Time-discounted present value of FutureCashflow
	TotalNPV        int64 // ClaimableNow + FutureNPV (strictly <= RemainingLocked)
	HaircutBps      int64 // Effective total discount haircut in basis points [0, 10000]
}

var (
	ErrInvalidKind        = errors.New("flowcurve: invalid curve kind")
	ErrInvalidDeposit     = errors.New("flowcurve: deposit must be positive")
	ErrInvalidTimeRange   = errors.New("flowcurve: end must be strictly after start")
	ErrInvalidCliff       = errors.New("flowcurve: cliff must satisfy start < cliff <= end")
	ErrInvalidCliffAmount = errors.New("flowcurve: cliff amount must be in [0, deposit]")
	ErrInvalidPower       = errors.New("flowcurve: exponential power must be 2, 3, or 4")
	ErrEmptyTranches      = errors.New("flowcurve: tranche curve requires at least one tranche")
	ErrTooManyTranches    = errors.New("flowcurve: exceeds maximum tranche count")
	ErrInvalidTranche     = errors.New("flowcurve: invalid tranche timestamp or amount")
	ErrTrancheSumMismatch = errors.New("flowcurve: sum of tranche amounts must equal deposit")
	ErrInvalidPauseState  = errors.New("flowcurve: invalid pause state")
)

// Tranche defines a single discrete unlock milestone.
type Tranche struct {
	UnlockAt        int64
	Amount          int64
	RequireApproval bool
	Approved        bool
}

// CurveSpec completely describes a deterministic vesting schedule.
type CurveSpec struct {
	Kind        CurveKind
	Deposit     int64
	Start       int64
	End         int64
	Cliff       int64     // CurveCliffLinear only: start < Cliff <= End
	CliffAmount int64     // CurveCliffLinear only: 0 means proportional catch-up
	Power       uint8     // CurveExponential only: 2, 3, or 4
	Tranches    []Tranche // CurveTranche only
	PausedAt    int64     // 0 when running; unix timestamp when paused
	TotalPaused int64     // cumulative completed pause seconds
}

// MulDiv computes floor(a * b / denom) using exact 128-bit intermediate
// arithmetic so a * b never overflows int64.
// Panics if a < 0, b < 0, denom <= 0, or the final quotient overflows int64.
func MulDiv(a, b, denom int64) int64 {
	if a < 0 || b < 0 {
		panic("flowcurve: MulDiv negative operand")
	}
	if denom <= 0 {
		panic("flowcurve: MulDiv non-positive denominator")
	}
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	d := uint64(denom)
	if hi >= d {
		panic("flowcurve: MulDiv quotient overflow")
	}
	q, _ := bits.Div64(hi, lo, d)
	if q > uint64(math.MaxInt64) {
		panic("flowcurve: MulDiv int64 overflow")
	}
	return int64(q)
}

// MulDivCeil computes ceil(a * b / denom) using exact 128-bit intermediate
// arithmetic so a * b never overflows int64 and rounding never accelerates vesting.
func MulDivCeil(a, b, denom int64) int64 {
	if a < 0 || b < 0 {
		panic("flowcurve: MulDivCeil negative operand")
	}
	if denom <= 0 {
		panic("flowcurve: MulDivCeil non-positive denominator")
	}
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	d := uint64(denom)
	if hi >= d {
		panic("flowcurve: MulDivCeil quotient overflow")
	}
	q, rem := bits.Div64(hi, lo, d)
	if rem > 0 {
		q++
	}
	if q > uint64(math.MaxInt64) {
		panic("flowcurve: MulDivCeil int64 overflow")
	}
	return int64(q)
}

// ValidateSpec verifies all structural and arithmetic invariants of a CurveSpec.
func ValidateSpec(spec CurveSpec) error {
	if spec.Deposit <= 0 {
		return ErrInvalidDeposit
	}
	if spec.Start < 0 || spec.End <= spec.Start {
		return ErrInvalidTimeRange
	}
	if spec.TotalPaused < 0 || spec.PausedAt < 0 {
		return ErrInvalidPauseState
	}

	switch spec.Kind {
	case CurveLinear:
		return nil

	case CurveCliffLinear:
		if spec.Cliff <= spec.Start || spec.Cliff > spec.End {
			return ErrInvalidCliff
		}
		if spec.CliffAmount < 0 || spec.CliffAmount > spec.Deposit {
			return ErrInvalidCliffAmount
		}
		return nil

	case CurveTranche:
		if len(spec.Tranches) == 0 {
			return ErrEmptyTranches
		}
		if len(spec.Tranches) > MaxTranches {
			return ErrTooManyTranches
		}
		var sum int64
		var prevTime int64 = -1
		for _, tr := range spec.Tranches {
			if tr.Amount <= 0 {
				return ErrInvalidTranche
			}
			if tr.UnlockAt < spec.Start || tr.UnlockAt > spec.End {
				return ErrInvalidTranche
			}
			if prevTime >= 0 && tr.UnlockAt <= prevTime {
				return ErrInvalidTranche
			}
			if sum > math.MaxInt64-tr.Amount {
				return ErrTrancheSumMismatch
			}
			sum += tr.Amount
			prevTime = tr.UnlockAt
		}
		if sum != spec.Deposit {
			return ErrTrancheSumMismatch
		}
		return nil

	case CurveExponential:
		if spec.Power < 2 || spec.Power > 4 {
			return ErrInvalidPower
		}
		return nil

	default:
		return ErrInvalidKind
	}
}

// EffectiveTime converts wall-clock unix timestamp `now` into schedule-relative
// time after accounting for active and historical pauses.
func EffectiveTime(spec CurveSpec, now int64) int64 {
	t := now
	if spec.PausedAt > 0 && t > spec.PausedAt {
		t = spec.PausedAt
	}
	return t - spec.TotalPaused
}

// EffectiveEnd returns the projected wall-clock timestamp when the schedule
// completes, given current TotalPaused (and current pause duration if paused at now).
func EffectiveEnd(spec CurveSpec, now int64) int64 {
	extra := spec.TotalPaused
	if spec.PausedAt > 0 && now > spec.PausedAt {
		extra += now - spec.PausedAt
	}
	return spec.End + extra
}

// VestedAt returns the cumulative amount vested (in base units) at unix
// timestamp `now`. The returned value is strictly guaranteed to be in
// [0, spec.Deposit].
func VestedAt(spec CurveSpec, now int64) int64 {
	if spec.Deposit <= 0 || spec.End <= spec.Start {
		return 0
	}
	eff := EffectiveTime(spec, now)

	switch spec.Kind {
	case CurveLinear:
		if eff <= spec.Start {
			return 0
		}
		if eff >= spec.End {
			return spec.Deposit
		}
		return MulDiv(spec.Deposit, eff-spec.Start, spec.End-spec.Start)

	case CurveCliffLinear:
		if eff < spec.Cliff {
			return 0
		}
		if eff >= spec.End {
			return spec.Deposit
		}
		if spec.CliffAmount == 0 {
			// Standard proportional catch-up cliff.
			return MulDiv(spec.Deposit, eff-spec.Start, spec.End-spec.Start)
		}
		if spec.End == spec.Cliff {
			return spec.Deposit
		}
		remaining := spec.Deposit - spec.CliffAmount
		return spec.CliffAmount + MulDiv(remaining, eff-spec.Cliff, spec.End-spec.Cliff)

	case CurveTranche:
		var unlocked int64
		for _, tr := range spec.Tranches {
			if eff >= tr.UnlockAt && (!tr.RequireApproval || tr.Approved) {
				unlocked += tr.Amount
			}
		}
		if unlocked > spec.Deposit {
			return spec.Deposit
		}
		return unlocked

	case CurveExponential:
		if eff <= spec.Start {
			return 0
		}
		if eff >= spec.End {
			return spec.Deposit
		}
		dur := spec.End - spec.Start
		elapsed := eff - spec.Start
		ratio := MulDiv(elapsed, fpScale, dur) // [0, 1e9]
		powered := ratio
		for i := uint8(1); i < spec.Power; i++ {
			powered = MulDiv(powered, ratio, fpScale)
		}
		return MulDiv(spec.Deposit, powered, fpScale)

	default:
		return 0
	}
}

// FlowRatePerSec estimates the instantaneous unlock rate in base units per
// second at timestamp `now`. Returns 0 when paused, outside active streaming
// windows, or for discrete tranche schedules.
func FlowRatePerSec(spec CurveSpec, now int64) int64 {
	if spec.PausedAt > 0 {
		return 0
	}
	eff := EffectiveTime(spec, now)
	if eff < spec.Start || eff >= spec.End {
		return 0
	}
	switch spec.Kind {
	case CurveLinear:
		return spec.Deposit / (spec.End - spec.Start)
	case CurveCliffLinear:
		if eff < spec.Cliff {
			return 0
		}
		if spec.CliffAmount == 0 {
			return spec.Deposit / (spec.End - spec.Start)
		}
		if spec.End <= spec.Cliff {
			return 0
		}
		return (spec.Deposit - spec.CliffAmount) / (spec.End - spec.Cliff)
	case CurveExponential:
		// Finite-difference derivative over 1 second (or full remaining step).
		v0 := VestedAt(spec, now)
		v1 := VestedAt(spec, now+1)
		if v1 > v0 {
			return v1 - v0
		}
		return 0
	default:
		return 0
	}
}

// SampleCurve returns `points` vested amounts sampled evenly from Start to End
// (in schedule time, ignoring current pause freeze so the full shape is shown).
func SampleCurve(spec CurveSpec, points int) []int64 {
	if points < 2 {
		points = 2
	}
	// Evaluate on a clean unpaused copy so the full planned shape is visible.
	clean := spec
	clean.PausedAt = 0
	clean.TotalPaused = 0

	out := make([]int64, points)
	dur := clean.End - clean.Start
	for i := 0; i < points; i++ {
		t := clean.Start + MulDiv(dur, int64(i), int64(points-1))
		out[i] = VestedAt(clean, t)
	}
	return out
}

// RenderASCII builds a compact deterministic ASCII vesting chart suitable for
// gnoweb Markdown rendering, marking the current effective timestamp with '|'.
func RenderASCII(spec CurveSpec, now int64, width, height int) string {
	if width < 12 {
		width = 12
	}
	if width > 64 {
		width = 64
	}
	if height < 4 {
		height = 4
	}
	if height > 12 {
		height = 12
	}

	samples := SampleCurve(spec, width)
	dur := spec.End - spec.Start
	eff := EffectiveTime(spec, now)

	nowCol := -1
	if dur > 0 {
		if eff <= spec.Start {
			nowCol = 0
		} else if eff >= spec.End {
			nowCol = width - 1
		} else {
			nowCol = int(MulDiv(int64(width-1), eff-spec.Start, dur))
		}
	}

	var b strings.Builder
	for row := height - 1; row >= 0; row-- {
		if row == height-1 {
			b.WriteString("100% |")
		} else if row == height/2 {
			b.WriteString(" 50% |")
		} else if row == 0 {
			b.WriteString("  0% |")
		} else {
			b.WriteString("     |")
		}

		for col := 0; col < width; col++ {
			level := int(MulDiv(int64(height-1), samples[col], spec.Deposit))
			switch {
			case col == nowCol && level == row:
				b.WriteByte('*')
			case level == row:
				b.WriteByte('#')
			case level > row && col <= nowCol:
				b.WriteByte(':')
			case col == nowCol:
				b.WriteByte('|')
			default:
				b.WriteByte(' ')
			}
		}
		b.WriteByte('\n')
	}
	b.WriteString("     +")
	for col := 0; col < width; col++ {
		b.WriteByte('-')
	}
	b.WriteString("\n      Start")
	pad := width - 8
	if pad < 1 {
		pad = 1
	}
	for i := 0; i < pad; i++ {
		b.WriteByte(' ')
	}
	b.WriteString("End")
	return b.String()
}

// discountCashflow computes exact integer PV = floor(amount / (1 + r * dt / year))
// using 128-bit MulDiv with zero floating-point operations.
func discountCashflow(amount, dtSec, discountBps int64) int64 {
	if amount <= 0 {
		return 0
	}
	if dtSec <= 0 || discountBps <= 0 {
		return amount
	}
	base := npvBpsScale * secondsPerYear // 3.1536e11 (safe int64)
	// Clamp dtSec to 100 years to guarantee discountBps*dtSec never overflows int64
	maxDt := int64(100) * secondsPerYear
	if dtSec > maxDt {
		dtSec = maxDt
	}
	denom := base + discountBps*dtSec
	return MulDiv(amount, base, denom)
}

// DiscountedNPV computes the deterministic on-chain Net Present Value of a
// stream's remaining cashflows at annual discount rate `discountBps` (0..10000).
// Turns irrevocable vesting streams into instantaneously priceable amortizing bonds
// for DeFi lending, factoring, and OTC pricing — strictly O(1) gas, zero floats.
func DiscountedNPV(spec CurveSpec, now, withdrawn, discountBps int64) NPVQuote {
	if withdrawn < 0 {
		withdrawn = 0
	}
	rem := spec.Deposit - withdrawn
	if rem <= 0 {
		return NPVQuote{}
	}
	if discountBps < 0 {
		discountBps = 0
	}
	if discountBps > npvBpsScale {
		discountBps = npvBpsScale
	}

	vested := VestedAt(spec, now)
	claimable := vested - withdrawn
	if claimable < 0 {
		claimable = 0
	}
	if claimable > rem {
		claimable = rem
	}
	future := rem - claimable
	if future == 0 || discountBps == 0 {
		return NPVQuote{
			RemainingLocked: rem,
			ClaimableNow:    claimable,
			FutureCashflow:  future,
			FutureNPV:       future,
			TotalNPV:        rem,
			HaircutBps:      0,
		}
	}

	effNow := EffectiveTime(spec, now)
	var futureNPV int64

	if spec.Kind == CurveTranche {
		// Discount each remaining future tranche at its exact UnlockAt horizon.
		withdrawnLeft := withdrawn
		for _, tr := range spec.Tranches {
			trRem := tr.Amount
			if (!tr.RequireApproval || tr.Approved) && withdrawnLeft > 0 {
				if withdrawnLeft >= trRem {
					withdrawnLeft -= trRem
					trRem = 0
				} else {
					trRem -= withdrawnLeft
					withdrawnLeft = 0
				}
			}
			if trRem <= 0 {
				continue
			}
			if effNow >= tr.UnlockAt && (!tr.RequireApproval || tr.Approved) {
				// Already counted in claimableNow
				continue
			}
			dt := tr.UnlockAt - effNow
			if dt < 0 {
				dt = 0
			}
			futureNPV += discountCashflow(trRem, dt, discountBps)
		}
	} else {
		// Exact 12-slice midpoint quadrature over [startSlice, spec.End] using VestedAt
		// captures Linear, Cliff lump-sums, AND back-loaded Exponential (t^2/t^3/t^4) shapes!
		const slices = int64(12)
		startT := effNow
		if spec.Start > startT {
			startT = spec.Start
		}
		if startT >= spec.End {
			futureNPV = future
		} else {
			span := spec.End - startT
			clean := spec
			clean.PausedAt = 0
			clean.TotalPaused = 0
			prevV := vested
			if vStart := VestedAt(clean, startT); vStart > prevV {
				prevV = vStart
			}
			var accounted int64
			for i := int64(1); i <= slices; i++ {
				t0 := startT + MulDiv(span, i-1, slices)
				t1 := startT + MulDiv(span, i, slices)
				var v1 int64
				if i == slices {
					v1 = spec.Deposit
				} else {
					v1 = VestedAt(clean, t1)
				}
				dv := v1 - prevV
				if dv < 0 {
					dv = 0
				}
				if accounted+dv > future {
					dv = future - accounted
				}
				if dv > 0 {
					dtMid := ((t0 + t1) / 2) - effNow
					futureNPV += discountCashflow(dv, dtMid, discountBps)
					accounted += dv
				}
				prevV = v1
			}
			if leftover := future - accounted; leftover > 0 {
				futureNPV += discountCashflow(leftover, spec.End-effNow, discountBps)
			}
		}
	}

	if futureNPV > future {
		futureNPV = future
	}
	totalNPV := claimable + futureNPV
	haircutBps := int64(0)
	if rem > totalNPV {
		haircutBps = MulDiv(rem-totalNPV, npvBpsScale, rem)
	}
	return NPVQuote{
		RemainingLocked: rem,
		ClaimableNow:    claimable,
		FutureCashflow:  future,
		FutureNPV:       futureNPV,
		TotalNPV:        totalNPV,
		HaircutBps:      haircutBps,
	}
}
