// Package metrics computes trading performance metrics with integer math only,
// so every node gets the same answer.
//
// Returns are simple per-period returns in basis points (1 bp = 0.01%):
// 125 means +1.25% for that period, -300 means -3%.
package metrics

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// BP is one whole unit (100%) in basis points.
	BP = 10000
	// MinReturn is the worst allowed single-period return: -100%.
	MinReturn = -10000
	// MaxReturn is the best allowed single-period return: +500%.
	MaxReturn = 50000
	// EquityScale is the starting equity of a curve (1.0 = 1_000_000).
	EquityScale int64 = 1_000_000
	// equityCap stops a runaway curve from overflowing int64.
	equityCap int64 = 1_000_000_000_000_000
)

var (
	ErrEmpty      = errors.New("no returns given")
	ErrTooMany    = errors.New("too many returns")
	ErrBadNumber  = errors.New("returns must be whole numbers of basis points")
	ErrOutOfRange = errors.New("a return is outside -10000..50000 bp")
)

// ParseReturns reads a comma- or space-separated list of basis-point returns.
func ParseReturns(s string, max int) ([]int, error) {
	fields := strings.FieldsFunc(s, func(r rune) bool {
		return r == ',' || r == ' ' || r == '\n' || r == '\t' || r == ';'
	})
	if len(fields) == 0 {
		return nil, ErrEmpty
	}
	if len(fields) > max {
		return nil, ErrTooMany
	}
	out := make([]int, 0, len(fields))
	for _, f := range fields {
		v, err := strconv.Atoi(f)
		if err != nil {
			return nil, ErrBadNumber
		}
		if v < MinReturn || v > MaxReturn {
			return nil, ErrOutOfRange
		}
		out = append(out, v)
	}
	return out, nil
}

// Grow applies one period's return to an equity value.
func Grow(eq int64, r int) int64 {
	m := int64(BP + r)
	// Split to keep the product inside int64.
	next := (eq/BP)*m + (eq%BP)*m/BP
	if next > equityCap {
		return equityCap
	}
	if next < 0 {
		return 0
	}
	return next
}

// Equity returns the compounded equity curve, starting at EquityScale.
// The result has len(rets)+1 points.
func Equity(rets []int) []int64 {
	curve := make([]int64, 0, len(rets)+1)
	eq := EquityScale
	curve = append(curve, eq)
	for _, r := range rets {
		eq = Grow(eq, r)
		curve = append(curve, eq)
	}
	return curve
}

// TotalReturnBP is the compounded return over all periods, in bp.
func TotalReturnBP(rets []int) int64 {
	eq := EquityScale
	for _, r := range rets {
		eq = Grow(eq, r)
	}
	return (eq - EquityScale) * BP / EquityScale
}

// MaxDrawdownBP is the deepest peak-to-trough fall of the equity curve, in bp
// (a positive number; 2500 means the curve fell 25% from a previous high).
func MaxDrawdownBP(rets []int) int64 {
	eq := EquityScale
	peak := eq
	var worst int64
	for _, r := range rets {
		eq = Grow(eq, r)
		if eq > peak {
			peak = eq
		}
		if peak > 0 {
			dd := (peak - eq) * BP / peak
			if dd > worst {
				worst = dd
			}
		}
	}
	return worst
}

// WinRateBP is the share of periods with a positive return, in bp.
func WinRateBP(rets []int) int64 {
	if len(rets) == 0 {
		return 0
	}
	wins := 0
	for _, r := range rets {
		if r > 0 {
			wins++
		}
	}
	return int64(wins) * BP / int64(len(rets))
}

// MeanBPx100 is the average per-period return in hundredths of a bp.
func MeanBPx100(rets []int) int64 {
	if len(rets) == 0 {
		return 0
	}
	var sum int64
	for _, r := range rets {
		sum += int64(r)
	}
	return sum * 100 / int64(len(rets))
}

// StdBPx100 is the sample standard deviation of returns in hundredths of a bp.
func StdBPx100(rets []int) int64 {
	n := int64(len(rets))
	if n < 2 {
		return 0
	}
	var sum, sumSq int64
	for _, r := range rets {
		v := int64(r)
		sum += v
		sumSq += v * v
	}
	// variance in bp^2, scaled by 10_000 so the root is in hundredths of a bp.
	num := n*sumSq - sum*sum
	if num <= 0 {
		return 0
	}
	varX1e4 := num * 10000 / (n * (n - 1))
	return ISqrt(varX1e4)
}

// SharpeX100 is the annualised Sharpe ratio (risk-free rate 0) times 100:
// mean / std * sqrt(periodsPerYear). 150 means a Sharpe of 1.50.
// It returns 0 when there are fewer than 2 periods or no variation.
func SharpeX100(rets []int, periodsPerYear int) int64 {
	if periodsPerYear <= 0 {
		return 0
	}
	std := StdBPx100(rets)
	if std == 0 {
		return 0
	}
	mean := MeanBPx100(rets)
	// ISqrt(ppy*10000) = 100*sqrt(ppy), which carries the x100 of the result.
	return mean * ISqrt(int64(periodsPerYear)*10000) / std
}

// ISqrt is the integer square root (floor) of n; 0 for n <= 0.
func ISqrt(n int64) int64 {
	if n <= 0 {
		return 0
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}

// FormatBP renders basis points as a signed percentage with two decimals,
// e.g. 1234 -> "+12.34%", -50 -> "-0.50%".
func FormatBP(bp int64) string {
	sign := "+"
	if bp < 0 {
		sign = "-"
		bp = -bp
	}
	return sign + strconv.FormatInt(bp/100, 10) + "." + pad2(bp%100) + "%"
}

// FormatX100 renders a value stored times 100 with two decimals,
// e.g. 150 -> "1.50", -25 -> "-0.25".
func FormatX100(v int64) string {
	sign := ""
	if v < 0 {
		sign = "-"
		v = -v
	}
	return sign + strconv.FormatInt(v/100, 10) + "." + pad2(v%100)
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}
