// Package qfw adds per-backer weights to Versura's quadratic-funding maths (package qf).
//
// A weight is in basis points: 10000 is full matching power, 0 is none. It is meant to be frozen
// when a backer first gives to a round, so a round can always be recomputed from its own state.
// With every weight at 10000 the results are identical to package qf.
//
// For one project, with backer totals d_i and weights w_i (bps):
//
//	S = sum_i floor( floor(1e6 * sqrt(d_i)) * w_i / 1e4 )
//	D = sum_i floor( d_i * w_i^2 / 1e8 )
//	E = max(0, S^2/1e12 - D)          (use qf.Excess(S, D))
//
// D carries the weight squared so that two half-weight backers are not treated as zero.
// Both terms are monotone in d_i, so the per-gift deltas below add up exactly to the totals above.
package qfw

import (
	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
	"gno.land/p/onbloc/uint256/v0"
)

// FullBps is full matching power (1.0x).
const FullBps uint64 = 10000

func checkBps(bps uint64) {
	if bps > FullBps {
		panic("qfw: weight above 10000 bps")
	}
}

// scoreTerm returns floor(qf.SqrtScaled(total) * bps / 1e4).
func scoreTerm(total, bps uint64) uint64 {
	v := uint256.NewUint(qf.SqrtScaled(total))
	v.Mul(v, uint256.NewUint(bps))
	v.Div(v, uint256.NewUint(FullBps))
	return v.Uint64()
}

// moneyTerm returns floor(total * bps^2 / 1e8).
func moneyTerm(total, bps uint64) uint64 {
	v := uint256.NewUint(total)
	v.Mul(v, uint256.NewUint(bps))
	v.Mul(v, uint256.NewUint(bps))
	v.Div(v, uint256.NewUint(FullBps*FullBps))
	return v.Uint64()
}

// ScoreDelta is the change to a project's score S when one backer's total goes from before to after
// (after >= before) at weight bps.
func ScoreDelta(before, after, bps uint64) uint64 {
	checkBps(bps)
	if after < before {
		panic("qfw: total cannot decrease")
	}
	return scoreTerm(after, bps) - scoreTerm(before, bps)
}

// MoneyDelta is the change to a project's weighted money D for the same step.
func MoneyDelta(before, after, bps uint64) uint64 {
	checkBps(bps)
	if after < before {
		panic("qfw: total cannot decrease")
	}
	return moneyTerm(after, bps) - moneyTerm(before, bps)
}

// Excess is a convenience wrapper: the project's matching weight from its weighted S and D.
func Excess(s, d uint64) uint64 { return qf.Excess(s, d) }
