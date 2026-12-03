package uhodl

import "math/bits"

// Community pool accounting.
//
// Penalties are shared among active savers in proportion to their locked
// balance at the moment the penalty arrives, using a reward-per-share
// accumulator: every saver's share is computed lazily, so a penalty costs the
// same gas whether there are 2 savers or 20,000.
//
//   acc         grows by penalty * accScale / totalShares at each penalty
//   pending(g)  = g.Balance * acc / accScale - g.rewardDebt
//
// Solvency: rounding always goes down, any remainder stays in
// `undistributed`, and every bonus is capped by `bonusReserve`, the amount
// actually handed out, so the realm can never owe more than it holds.

const accScale uint64 = 1_000_000_000

var (
	totalShares    int64  // sum of balances of active goals, in ugnot
	acc            uint64 // accumulated bonus per share, scaled by accScale
	undistributed  int64  // pool coins not yet assigned to anyone
	bonusReserve   int64  // pool coins assigned to savers but not yet paid
	totalPenalties int64  // all penalties ever collected
)

func addShares(amount int64)    { totalShares += amount }
func removeShares(amount int64) { totalShares -= amount }

// debtFor is the part of the accumulator a balance has already been credited.
func debtFor(balance int64) uint64 {
	return mulDiv(uint64(balance), acc, accScale)
}

// pendingFor is the bonus earned by g since its last settlement.
func pendingFor(g *Goal) int64 {
	if g.Balance <= 0 {
		return 0
	}
	owed := debtFor(g.Balance)
	if owed <= g.rewardDebt {
		return 0
	}
	return int64(owed - g.rewardDebt)
}

// settle moves the pending bonus of g into g.accrued and returns the total
// bonus g is owed, capped by what the pool really holds.
func settle(g *Goal) int64 {
	g.accrued += pendingFor(g)
	g.rewardDebt = debtFor(g.Balance)
	if g.accrued > bonusReserve {
		g.accrued = bonusReserve
	}
	return g.accrued
}

// takeFromReserve removes a paid-out or forfeited bonus from the reserve.
func takeFromReserve(amount int64) {
	if amount > bonusReserve {
		amount = bonusReserve
	}
	bonusReserve -= amount
}

// distribute shares amount among all active savers.
func distribute(amount int64) {
	if amount <= 0 {
		return
	}
	amount += undistributed
	undistributed = 0

	if totalShares <= 0 {
		// Nobody is saving right now: keep it for the next penalty.
		undistributed = amount
		return
	}
	inc := mulDiv(uint64(amount), accScale, uint64(totalShares))
	if inc == 0 {
		undistributed = amount
		return
	}
	next, carry := bits.Add64(acc, inc, 0)
	if carry != 0 {
		undistributed = amount
		return
	}
	acc = next
	handed := int64(mulDiv(inc, uint64(totalShares), accScale))
	bonusReserve += handed
	undistributed = amount - handed
}

// PoolSize returns the community pool in ugnot: coins assigned to savers but
// not yet paid, plus coins waiting for the next distribution.
func PoolSize() int64 {
	return bonusReserve + undistributed
}

// mulDiv returns floor(a*b/c) using a 128-bit intermediate product.
func mulDiv(a, b, c uint64) uint64 {
	if c == 0 {
		panic("division by zero")
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= c {
		panic("overflow")
	}
	q, _ := bits.Div64(hi, lo, c)
	return q
}
