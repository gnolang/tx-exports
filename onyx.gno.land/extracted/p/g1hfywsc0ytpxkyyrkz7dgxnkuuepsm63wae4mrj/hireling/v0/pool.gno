package hireling

import (
	"math"
	"math/bits"
)

// rewardPrecision scales AccRewardPerShare (issue #19 U6: 1e6, not 1e12).
const rewardPrecision int64 = 1_000_000

// mulDiv returns floor(a*b/c) for a, b >= 0 and c > 0, using a 128-bit
// intermediate so the product cannot overflow (NFR-04). It panics if the
// result does not fit in int64.
func mulDiv(a, b, c int64) int64 {
	q, _ := mulDivRem(a, b, c)
	return q
}

// mulDivCeil is mulDiv rounded up. Only RewardDebt uses it.
func mulDivCeil(a, b, c int64) int64 {
	q, r := mulDivRem(a, b, c)
	if r != 0 {
		if q == math.MaxInt64 {
			panic("hireling: pool overflow")
		}
		q++
	}
	return q
}

func mulDivRem(a, b, c int64) (int64, uint64) {
	if a < 0 || b < 0 || c <= 0 {
		panic("hireling: invalid pool arithmetic")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("hireling: pool overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(c))
	if q > uint64(math.MaxInt64) {
		panic("hireling: pool overflow")
	}
	return int64(q), r
}

// Pool is a share-based pool (PRD section 9.3). The realm owns the instances.
// Rounding always favours the pool, so the sum of all holders' values never
// exceeds TotalAmount.
type Pool struct {
	TotalShares       int64
	TotalAmount       int64
	AccRewardPerShare int64
}

// Deposit adds amount and returns the minted shares. The first share is 1:1.
func (p *Pool) Deposit(amount int64) (shares int64) {
	if amount <= 0 {
		panic("hireling: deposit must be positive")
	}
	if p.TotalShares == 0 {
		shares = amount
	} else {
		// TODO(#12): awaiting Ancung: shares > 0 with TotalAmount == 0 (fully
		// slashed) is undecided; today mulDiv panics on the zero divisor.
		shares = mulDiv(amount, p.TotalShares, p.TotalAmount)
		if shares == 0 {
			panic("hireling: deposit too small")
		}
	}
	if p.TotalAmount > math.MaxInt64-amount || p.TotalShares > math.MaxInt64-shares {
		panic("hireling: pool overflow")
	}
	p.TotalShares += shares
	p.TotalAmount += amount
	return shares
}

// Withdraw burns shares and returns their value.
func (p *Pool) Withdraw(shares int64) (amount int64) {
	if shares < 0 || shares > p.TotalShares {
		panic("hireling: not enough shares")
	}
	amount = p.ValueOf(shares)
	p.TotalShares -= shares
	p.TotalAmount -= amount
	return amount
}

// ValueOf returns floor(shares * TotalAmount / TotalShares).
func (p *Pool) ValueOf(shares int64) int64 {
	if p.TotalShares == 0 {
		return 0
	}
	return mulDiv(shares, p.TotalAmount, p.TotalShares)
}

// Slash removes floor(TotalAmount * bps / 10000) from the pool in one
// operation and returns it. Shares are unchanged.
func (p *Pool) Slash(bps int64) (removed int64) {
	if bps < 0 || bps > 10_000 {
		panic("hireling: invalid bps")
	}
	removed = mulDiv(p.TotalAmount, bps, 10_000)
	p.TotalAmount -= removed
	return removed
}

// AddReward distributes amount pro rata to the current shares. It panics when
// there are no shares; the realm sends that amount to the Treasury instead.
func (p *Pool) AddReward(amount int64) {
	if amount < 0 {
		panic("hireling: reward must not be negative")
	}
	if p.TotalShares == 0 {
		panic("hireling: no shares to reward")
	}
	inc := mulDiv(amount, rewardPrecision, p.TotalShares)
	if p.AccRewardPerShare > math.MaxInt64-inc {
		panic("hireling: reward index overflow")
	}
	p.AccRewardPerShare += inc
}

// RewardDebt returns the reward debt to record for shares at the current
// AccRewardPerShare (issue #19 U6). It rounds up, so a later PendingReward
// never exceeds the holder's true share and total payouts never exceed the
// rewards added.
func (p *Pool) RewardDebt(shares int64) int64 {
	return mulDivCeil(shares, p.AccRewardPerShare, rewardPrecision)
}

// PendingReward returns the reward earned by shares since rewardDebt was
// recorded.
func (p *Pool) PendingReward(shares, rewardDebt int64) int64 {
	acc := mulDiv(shares, p.AccRewardPerShare, rewardPrecision)
	if acc < rewardDebt {
		return 0
	}
	return acc - rewardDebt
}
