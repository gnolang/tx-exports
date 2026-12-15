// Package tranchemath provides pure, deterministic, overflow-safe integer arithmetic
// for hybrid block-height streaming and milestone-gated treasury grants on Gno.land.
//
// All calculations are integer-only (ugnot), free of floating-point nondeterminism,
// and satisfy exact conservation: claimed + claimable + refundable == deposited.
package tranchemath

import (
	"strconv"
	"strings"
)

// Schedule defines a continuous linear stream bounded by [StartHeight, EndHeight]
// with an optional cliff at CliffHeight (StartHeight <= CliffHeight <= EndHeight).
// Before CliffHeight, zero stream ugnot is vested. At or after CliffHeight,
// vesting is pro-rata from StartHeight through EndHeight (inclusive).
type Schedule struct {
	StreamAmount int64
	StartHeight  int64
	CliffHeight  int64
	EndHeight    int64
}

// ValidateSchedule checks every structural invariant of a stream schedule.
// If StreamAmount == 0 (pure milestone grant), heights are still validated for ordering.
func ValidateSchedule(s Schedule) string {
	if s.StreamAmount < 0 {
		return "stream amount cannot be negative"
	}
	if s.StartHeight < 0 || s.CliffHeight < 0 || s.EndHeight < 0 {
		return "block heights cannot be negative"
	}
	if s.StreamAmount == 0 {
		if s.EndHeight < s.StartHeight {
			return "end height must be >= start height"
		}
		if s.CliffHeight < s.StartHeight || s.CliffHeight > s.EndHeight {
			return "cliff height must lie within [start, end]"
		}
		return ""
	}
	if s.EndHeight <= s.StartHeight {
		return "end height must be strictly greater than start height for streaming grants"
	}
	if s.CliffHeight < s.StartHeight || s.CliffHeight > s.EndHeight {
		return "cliff height must lie within [start, end]"
	}
	return ""
}

// MulDivFloor computes floor((a * b) / d) for non-negative int64 values without
// intermediate 64-bit signed overflow. Panics if a < 0, b < 0, or d <= 0.
func MulDivFloor(a, b, d int64) int64 {
	if a < 0 || b < 0 || d <= 0 {
		panic("tranchemath: invalid MulDivFloor arguments")
	}
	if a == 0 || b == 0 {
		return 0
	}
	// Exact quotient + remainder decomposition:
	// a = q*d + r  =>  (a*b)/d = q*b + (r*b)/d
	// When r*b could still overflow, split b into qb*d + rb as well.
	qa, ra := a/d, a%d
	qb, rb := b/d, b%d

	// Term 1: qa * b (caller guarantees final result fits in int64 when b <= d,
	// or when a <= d; handle both orientations cleanly).
	// If b <= d, qb == 0 (except b == d => return a).
	if b == d {
		return a
	}
	if a == d {
		return b
	}

	// Standard overflow-free computation using 64-bit unsigned high/low split:
	// a = aHi*2^31 + aLo, b = bHi*2^31 + bLo, or decompose iteratively.
	// Using Russian peasant modular multiplication: exact for all 0 <= a,b < 2^63
	// whenever floor(a*b/d) fits in int64.
	_ = qa
	_ = ra
	_ = qb
	_ = rb

	var qTotal uint64
	var rTotal uint64
	ua := uint64(a)
	ub := uint64(b)
	ud := uint64(d)

	// Reduce ua modulo ud first so every addition stays small.
	qTotal = (ua / ud) * ub
	remA := ua % ud

	// Compute (remA * ub) / ud via binary double-and-add modulo ud.
	// Maintain invariant: 0 <= remA < ud, 0 <= rTotal < ud.
	var addQ uint64
	curRem := remA
	curQ := uint64(0)
	for ub > 0 {
		if ub&1 == 1 {
			addQ += curQ
			// Add curRem into rTotal without uint64 overflow:
			if rTotal >= ud-curRem {
				rTotal -= ud - curRem
				addQ++
			} else {
				rTotal += curRem
			}
		}
		ub >>= 1
		if ub > 0 {
			curQ <<= 1
			if curRem >= ud-curRem {
				curRem -= ud - curRem
				curQ++
			} else {
				curRem += curRem
			}
		}
	}
	return int64(qTotal + addQ)
}

// VestedStreamAt returns how many stream ugnot have vested by effectiveHeight.
// pausedBlocks is the cumulative number of blocks the stream was paused within
// its active window (shifted right so pausing delays vesting cleanly without
// forfeiting already-accrued funds).
func VestedStreamAt(s Schedule, nowHeight int64, pausedBlocks int64) int64 {
	if s.StreamAmount <= 0 {
		return 0
	}
	if pausedBlocks < 0 {
		pausedBlocks = 0
	}
	eff := nowHeight - pausedBlocks
	if eff < s.CliffHeight || eff <= s.StartHeight {
		return 0
	}
	if eff >= s.EndHeight {
		return s.StreamAmount
	}
	elapsed := eff - s.StartHeight
	duration := s.EndHeight - s.StartHeight
	return MulDivFloor(s.StreamAmount, elapsed, duration)
}

// Settlement summarizes the exact ugnot accounting of a hybrid grant at a point in time.
type Settlement struct {
	TotalDeposited    int64
	StreamVested      int64
	MilestonesUnlocked int64
	TotalEarned       int64
	AlreadyClaimed    int64
	ClaimableNow      int64
	UnvestedStream    int64
	LockedMilestones  int64
	RefundableOnCancel int64
}

// ComputeSettlement evaluates exact earned, claimable, and refundable balances.
// Conservation invariant guaranteed:
//
//	AlreadyClaimed + ClaimableNow + RefundableOnCancel == TotalDeposited
func ComputeSettlement(
	s Schedule,
	nowHeight int64,
	pausedBlocks int64,
	milestonesTotal int64,
	milestonesApproved int64,
	alreadyClaimed int64,
) Settlement {
	totalDeposited := s.StreamAmount + milestonesTotal
	if milestonesApproved < 0 {
		milestonesApproved = 0
	}
	if milestonesApproved > milestonesTotal {
		milestonesApproved = milestonesTotal
	}
	vested := VestedStreamAt(s, nowHeight, pausedBlocks)
	earned := vested + milestonesApproved
	if earned < alreadyClaimed {
		// Floor earned at alreadyClaimed so rounding or pause adjustments
		// can never claw back already-settled funds.
		earned = alreadyClaimed
	}
	if earned > totalDeposited {
		earned = totalDeposited
	}
	claimable := earned - alreadyClaimed
	refundable := totalDeposited - earned
	unvestedStream := s.StreamAmount - vested
	if unvestedStream < 0 {
		unvestedStream = 0
	}
	lockedMilestones := milestonesTotal - milestonesApproved
	if lockedMilestones < 0 {
		lockedMilestones = 0
	}
	return Settlement{
		TotalDeposited:     totalDeposited,
		StreamVested:       vested,
		MilestonesUnlocked: milestonesApproved,
		TotalEarned:        earned,
		AlreadyClaimed:     alreadyClaimed,
		ClaimableNow:       claimable,
		UnvestedStream:     unvestedStream,
		LockedMilestones:   lockedMilestones,
		RefundableOnCancel: refundable,
	}
}

// ProgressBps returns progress in basis points [0, 10000] (10000 = 100.00%).
func ProgressBps(done, total int64) int64 {
	if total <= 0 || done <= 0 {
		return 0
	}
	if done >= total {
		return 10000
	}
	return MulDivFloor(done, 10000, total)
}

// FormatUgnot formats an integer ugnot amount as human-readable GNOT (6 decimals),
// e.g. 1500000 -> "1.500000 GNOT".
func FormatUgnot(ugnot int64) string {
	sign := ""
	v := ugnot
	if v < 0 {
		sign = "-"
		v = -v
	}
	whole := v / 1000000
	frac := v % 1000000
	fs := strconv.FormatInt(frac, 10)
	if len(fs) < 6 {
		fs = strings.Repeat("0", 6-len(fs)) + fs
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

// FormatBps formats basis points as percentage with two decimals, e.g. 3750 -> "37.50%".
func FormatBps(bps int64) string {
	if bps < 0 {
		bps = 0
	}
	if bps > 10000 {
		bps = 10000
	}
	whole := bps / 100
	frac := bps % 100
	fs := strconv.FormatInt(frac, 10)
	if len(fs) < 2 {
		fs = "0" + fs
	}
	return strconv.FormatInt(whole, 10) + "." + fs + "%"
}

// RenderProgressBar renders a clean deterministic Unicode-free ASCII progress bar
// safe for gnoweb Markdown tables and terminals: "[########------------] 40.00%".
func RenderProgressBar(done, total int64, width int) string {
	if width < 4 {
		width = 4
	}
	if width > 40 {
		width = 40
	}
	bps := ProgressBps(done, total)
	filled := int(MulDivFloor(bps, int64(width), 10000))
	if filled > width {
		filled = width
	}
	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", width-filled) + "] " + FormatBps(bps)
}
