// Package pool implements parimutuel (pari-mutuel) betting math.
//
// A Pool holds stakes on N mutually exclusive outcomes. When one outcome
// wins, the whole pool (minus an optional fee) is shared among the backers
// of that outcome, pro rata to their stake:
//
//	payout = stake * (total - fee) / winningStake   (rounded down)
//
// Rounding always goes down, so the sum of payouts never exceeds what is
// distributable. The leftover ("dust") is at most one unit per winning
// bettor; callers account for it explicitly (see Settlement.Dust).
//
// If nobody backed the winning outcome, everyone is refunded their stake
// and no fee is taken.
//
// The package is pure and generic: it knows nothing about who bets or what
// the outcomes mean, and uses integer arithmetic only. A 128-bit
// intermediate product makes payouts exact for any int64 amounts.
package pool

import (
	"errors"
	"math/bits"
	"strconv"
)

const (
	// MaxOutcomes bounds the number of outcomes in a pool.
	MaxOutcomes = 16
	// BpsDenominator is the basis-point scale: 10000 bps = 100%.
	BpsDenominator = 10000
)

var (
	ErrOutcomes = errors.New("pool: number of outcomes must be between 2 and " + strconv.Itoa(MaxOutcomes))
	ErrFee      = errors.New("pool: fee must be between 0 and 10000 bps")
	ErrOutcome  = errors.New("pool: outcome index out of range")
	ErrAmount   = errors.New("pool: amount must be positive")
	ErrOverflow = errors.New("pool: total stake would overflow")
	ErrStake    = errors.New("pool: stake must be between 0 and the winning stake")
)

// Pool tracks the stake on each outcome. The zero value is not usable;
// create pools with New.
type Pool struct {
	stakes []int64
	total  int64
	feeBps int64
}

// New returns an empty pool with n outcomes and a fee in basis points.
func New(n int, feeBps int64) (*Pool, error) {
	if n < 2 || n > MaxOutcomes {
		return nil, ErrOutcomes
	}
	if feeBps < 0 || feeBps > BpsDenominator {
		return nil, ErrFee
	}
	return &Pool{stakes: make([]int64, n), feeBps: feeBps}, nil
}

// Add stakes amount on outcome.
func (p *Pool) Add(outcome int, amount int64) error {
	if outcome < 0 || outcome >= len(p.stakes) {
		return ErrOutcome
	}
	if amount <= 0 {
		return ErrAmount
	}
	if p.total > maxInt64-amount {
		return ErrOverflow
	}
	p.stakes[outcome] += amount
	p.total += amount
	return nil
}

// NumOutcomes returns the number of outcomes.
func (p *Pool) NumOutcomes() int { return len(p.stakes) }

// Total returns the sum of all stakes.
func (p *Pool) Total() int64 { return p.total }

// Stake returns the total stake on outcome (0 for an invalid index).
func (p *Pool) Stake(outcome int) int64 {
	if outcome < 0 || outcome >= len(p.stakes) {
		return 0
	}
	return p.stakes[outcome]
}

// FeeBps returns the fee in basis points.
func (p *Pool) FeeBps() int64 { return p.feeBps }

// ShareBps returns outcome's share of the pool in basis points, rounded
// down. This is the "implied probability" shown to bettors. It is 0 for an
// empty pool.
func (p *Pool) ShareBps(outcome int) int64 {
	if p.total == 0 {
		return 0
	}
	return mulDiv(p.Stake(outcome), BpsDenominator, p.total)
}

// Settlement describes how a pool pays out for a given winning outcome.
type Settlement struct {
	Winner        int
	Refund        bool  // true if nobody backed the winner: every bettor gets their stake back
	Fee           int64 // taken from the pool (0 on refund)
	Distributable int64 // total - Fee
	WinningStake  int64 // total stake on Winner
}

// Settle computes the settlement for winner.
func (p *Pool) Settle(winner int) (Settlement, error) {
	if winner < 0 || winner >= len(p.stakes) {
		return Settlement{}, ErrOutcome
	}
	s := Settlement{Winner: winner, WinningStake: p.stakes[winner]}
	if s.WinningStake == 0 {
		s.Refund = true
		s.Distributable = p.total
		return s, nil
	}
	s.Fee = mulDiv(p.total, p.feeBps, BpsDenominator)
	s.Distributable = p.total - s.Fee
	return s, nil
}

// Payout returns what a bettor with stake on the winning outcome receives
// (stake on other outcomes pays 0). In refund mode, pass the bettor's total
// stake: they get exactly that back.
func (s Settlement) Payout(winningStake int64) (int64, error) {
	if s.Refund {
		if winningStake < 0 {
			return 0, ErrStake
		}
		return winningStake, nil
	}
	if winningStake < 0 || winningStake > s.WinningStake {
		return 0, ErrStake
	}
	return mulDiv(winningStake, s.Distributable, s.WinningStake), nil
}

// Dust returns what is left undistributed after paying out paidTotal.
// Once every winner has been paid it is the rounding remainder, which is
// always less than the number of winning bettors.
func (s Settlement) Dust(paidTotal int64) int64 {
	return s.Distributable - paidTotal
}

const maxInt64 = int64(^uint64(0) >> 1)

// mulDiv returns floor(a*b/c) for non-negative a, b and positive c, using
// a 128-bit intermediate so a*b cannot overflow. Callers guarantee the
// result fits in int64 (it is always <= max(a, b) here, since a <= c or
// b <= c).
func mulDiv(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("pool: mulDiv: invalid operands")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("pool: mulDiv: result overflows")
	}
	q, _ := bits.Div64(hi, lo, uint64(c))
	if q > uint64(maxInt64) {
		panic("pool: mulDiv: result overflows")
	}
	return int64(q)
}
