package uhodl

import "math/bits"

// Community pool accounting, weighted by conviction.
//
// Penalties are shared among active savers in proportion to their *weight*:
// every deposit adds amount × days left until the goal unlocks (GNOT-days, in
// milli-GNOT-days to keep sums small). A saver who promised to hold 100 GNOT
// for a year earns twelve times the share of one who holds 100 GNOT for a
// month. Extending a lock adds balance × extra days. The weight of a goal is
// fixed between deposits, so a reward-per-share accumulator still works and a
// penalty costs the same gas whether there are 2 savers or 20,000:
//
//   acc         grows by penalty * accScale / totalWeight at each penalty
//   pending(g)  = g.weight * acc / accScale - g.rewardDebt
//
// Solvency: rounding always goes down, any remainder stays in
// `undistributed`, and every bonus is capped by `bonusReserve`, the amount
// actually handed out, so the realm can never owe more than it holds.

const accScale uint64 = 1_000_000_000

var (
	totalShares    int64  // sum of balances of active goals, in ugnot
	totalWeight    int64  // sum of weights of active goals, in milli-GNOT-days
	acc            uint64 // accumulated bonus per share, scaled by accScale
	undistributed  int64  // pool coins not yet assigned to anyone
	bonusReserve   int64  // pool coins assigned to savers but not yet paid
	totalPenalties int64  // all penalties ever collected
)

func addShares(amount int64)    { totalShares += amount }
func removeShares(amount int64) { totalShares -= amount }

// weightFor is the pool weight of `amount` ugnot locked for `days` days, in
// milli-GNOT-days. At most 10^12 × 3650 per goal, so sums fit in int64.
func weightFor(amount int64, days int64) int64 {
	return amount / 1000 * days
}

// addWeight credits g with `w` more pool weight. Settle g first.
func addWeight(g *Goal, w int64) {
	g.weight += w
	totalWeight += w
	g.rewardDebt = debtFor(g.weight)
}

// removeWeight takes g out of the pool. Settle g first.
func removeWeight(g *Goal) {
	totalWeight -= g.weight
	g.weight = 0
	g.rewardDebt = 0
}

// debtFor is the part of the accumulator a weight has already been credited,
// rounded up. Bonuses are measured from a rounded-up start to a rounded-down
// end, so each goal's bonus is at most its exact share, and the bonuses of all
// goals together never exceed the coins handed to the pool.
func debtFor(weight int64) uint64 {
	return mulDivUp(uint64(weight), acc, accScale)
}

// owedFor is the accumulator credited to a weight so far, rounded down.
func owedFor(weight int64) uint64 {
	return mulDiv(uint64(weight), acc, accScale)
}

// pendingFor is the bonus earned by g since its last settlement.
func pendingFor(g *Goal) int64 {
	if g.weight <= 0 {
		return 0
	}
	owed := owedFor(g.weight)
	if owed <= g.rewardDebt {
		return 0
	}
	return int64(owed - g.rewardDebt)
}

// settle moves the pending bonus of g into g.accrued and returns the total
// bonus g is owed, capped by what the pool really holds.
func settle(g *Goal) int64 {
	g.accrued += pendingFor(g)
	g.rewardDebt = debtFor(g.weight)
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

	if totalWeight <= 0 {
		// Nobody is saving right now: keep it for the next penalty.
		undistributed = amount
		return
	}
	inc := mulDiv(uint64(amount), accScale, uint64(totalWeight))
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
	handed := int64(mulDiv(inc, uint64(totalWeight), accScale))
	bonusReserve += handed
	undistributed = amount - handed
}

// PoolSize returns the community pool in ugnot: coins assigned to savers but
// not yet paid, plus coins waiting for the next distribution.
func PoolSize() int64 {
	return bonusReserve + undistributed
}

// mulDivUp returns ceil(a*b/c).
func mulDivUp(a, b, c uint64) uint64 {
	if c == 0 {
		panic("division by zero")
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= c {
		panic("overflow")
	}
	q, r := bits.Div64(hi, lo, c)
	if r != 0 {
		q++
	}
	return q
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

// TotalWeight returns the pool weight of all active goals, in
// milli-GNOT-days.
func TotalWeight() int64 { return totalWeight }

// GoalWeight returns goal id's share weight in the community pool, in
// milli-GNOT-days.
func GoalWeight(id uint64) int64 { return mustGetGoal(id).weight }
