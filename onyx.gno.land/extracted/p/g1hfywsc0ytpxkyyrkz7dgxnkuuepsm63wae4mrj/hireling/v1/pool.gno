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
	// RewardRemainder is the reward division remainder carried into the next
	// AddReward, in units of 1e-6 ugnot. It is below TotalShares right after
	// AddReward; a later Withdraw can leave it above, which is harmless.
	RewardRemainder int64
}

// Deposit adds amount and returns the minted shares. The first share is 1:1.
func (p *Pool) Deposit(amount int64) (shares int64) {
	if amount <= 0 {
		panic("hireling: deposit must be positive")
	}
	if p.TotalShares == 0 {
		shares = amount
	} else {
		// SlashVouchers never leaves shares > 0 with TotalAmount == 0, and
		// Withdraw never does either, so the divisor is never 0. The panic
		// in mulDiv is a safety net.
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

// cut removes amount from the pool value and leaves shares unchanged. It is
// used by SlashVouchers; the realm never slashes a pool on its own.
func (p *Pool) cut(amount int64) {
	if amount < 0 || amount > p.TotalAmount {
		panic("hireling: invalid slash amount")
	}
	p.TotalAmount -= amount
}

// AddReward distributes amount pro rata to the current shares. It panics when
// there are no shares; the realm sends that amount to the Treasury instead.
//
// The index step is floor((amount*1e6 + RewardRemainder) / TotalShares), and
// the division remainder is carried in RewardRemainder to the next call, so
// small rewards into a large pool are not rounded away (issue #26). The
// remainder is below TotalShares, in units of 1e-6 ugnot, so at most
// TotalShares/1e6 ugnot is carried at any time. If TotalShares changes, the
// carried part goes to whoever holds shares at the next AddReward (at most
// TotalShares/1e6 ugnot), spread over the new share count; payouts still never exceed
// the rewards added. When the pool empties the remainder stays in the pool, and later holders
// can receive it at the next AddReward; total payouts never exceed the rewards
// added.
func (p *Pool) AddReward(amount int64) {
	if amount < 0 {
		panic("hireling: reward must not be negative")
	}
	if p.TotalShares == 0 {
		panic("hireling: no shares to reward")
	}
	// 128-bit numerator: amount*1e6 + RewardRemainder.
	hi, lo := bits.Mul64(uint64(amount), uint64(rewardPrecision))
	lo, carry := bits.Add64(lo, uint64(p.RewardRemainder), 0)
	hi += carry
	if hi >= uint64(p.TotalShares) {
		panic("hireling: reward index overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(p.TotalShares))
	if q > uint64(math.MaxInt64) || p.AccRewardPerShare > math.MaxInt64-int64(q) {
		panic("hireling: reward index overflow")
	}
	p.AccRewardPerShare += int64(q)
	p.RewardRemainder = int64(r)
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
