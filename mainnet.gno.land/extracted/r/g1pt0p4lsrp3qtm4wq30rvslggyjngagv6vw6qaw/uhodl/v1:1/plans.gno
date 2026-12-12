package uhodl

import (
	"strconv"
	"time"
)

// Savings plans: fixed 30, 60 or 90-day locks that earn a fixed return.
//
// Returns are paid from a reward pool that the admin or anyone else funds in
// advance. A saver's return is reserved from the pool the moment they deposit,
// so every return the realm promises is already held by the realm. When the
// pool cannot cover a deposit, the deposit is refused instead of over-promising.
//
// Breaking a plan early forfeits its return, which goes back to the reward
// pool, and pays the usual penalty to the savers who keep their locks. Plan
// savers also earn their share of those penalties, like every other saver.
//
// The admin can change rates for new deposits, pause new plans, and take back
// reward-pool coins that nobody has been promised. The admin can never touch
// savers' balances or reserved returns.

// MaxRateBps caps a plan's return at 30% for its whole term.
const MaxRateBps int64 = 3000

var (
	admin       address
	planDays    = []int{30, 60, 90}
	planRates   = map[int]int64{30: 200, 60: 500, 90: 800} // basis points for the whole term
	plansPaused bool

	rewardPool     int64 // funded and not promised to anyone
	rewardReserved int64 // promised to active plans
	rewardFunded   int64 // all coins ever added to the reward pool
	rewardPaid     int64 // returns paid to savers who kept their plans
	rewardRefilled int64 // plan penalties that flowed back into the pool
)

func init() {
	// The realm's creator administers the reward pool. Hardcoded because on
	// an "inert" chain init() runs in the approver's transaction, so
	// OriginCaller() would make the approver the admin.
	admin = address("g1pt0p4lsrp3qtm4wq30rvslggyjngagv6vw6qaw")
}

// StartPlan opens a savings plan of 30, 60 or 90 days for the caller, saving
// the ugnot sent with the call, and returns its id. The plan's return is
// reserved from the reward pool straight away.
func StartPlan(cur realm, name string, days int) uint64 {
	caller := userCaller(cur)
	sent := sentUgnot()
	if plansPaused {
		panic("new plans are paused")
	}
	rate, ok := planRates[days]
	if !ok || rate == 0 {
		panic("choose a 30, 60 or 90-day plan")
	}
	if sent < MinDeposit {
		panic("send at least 0.1 GNOT to start a plan")
	}
	g := newGoal(caller, name, 0, days)
	g.Plan = days
	g.RateBps = rate
	addDeposit(g, caller, sent, g.CreatedAt)
	return g.ID
}

// FundRewards adds the ugnot sent with the call to the reward pool.
// Anyone can fund it.
func FundRewards(cur realm) {
	userCaller(cur)
	sent := sentUgnot()
	if sent <= 0 {
		panic("send some GNOT to fund the reward pool")
	}
	rewardPool += sent
	rewardFunded += sent
	held += sent
}

// SetPlanRates sets the return, in basis points for the whole term, of each
// plan. A rate of 0 closes that plan. Only new deposits use the new rates.
func SetPlanRates(cur realm, rate30, rate60, rate90 int64) {
	assertAdmin(userCaller(cur))
	for _, r := range []int64{rate30, rate60, rate90} {
		if r < 0 || r > MaxRateBps {
			panic("each rate must be between 0 and " + strconv.FormatInt(MaxRateBps, 10) + " basis points")
		}
	}
	planRates = map[int]int64{30: rate30, 60: rate60, 90: rate90}
}

// PausePlans stops (or resumes) new plans. Existing plans are not affected.
func PausePlans(cur realm, paused bool) {
	assertAdmin(userCaller(cur))
	plansPaused = paused
}

// WithdrawRewards sends unpromised reward-pool coins back to the admin.
func WithdrawRewards(cur realm, amount int64) {
	caller := userCaller(cur)
	assertAdmin(caller)
	if amount <= 0 || amount > rewardPool {
		panic("you can withdraw up to " + fmtGnot(rewardPool) + " of unpromised rewards")
	}
	rewardPool -= amount
	pay(cur, caller, amount)
}

// TransferAdmin hands the reward pool controls to another address.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(userCaller(cur))
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	admin = newAdmin
}

// Admin returns the address that controls the reward pool.
func Admin() address { return admin }

// PlanRate returns the return of a plan in basis points, or 0 if closed.
func PlanRate(days int) int64 { return planRates[days] }

// RewardPool returns the reward-pool coins not yet promised to anyone.
func RewardPool() int64 { return rewardPool }

// RewardReserved returns the returns promised to active plans.
func RewardReserved() int64 { return rewardReserved }

// MaxPlanDeposit returns the largest deposit a new plan of `days` can take
// with the current reward pool.
func MaxPlanDeposit(days int) int64 {
	rate := planRates[days]
	if rate == 0 || plansPaused {
		return 0
	}
	return rewardPool * 10_000 / rate
}

// reserveReward promises the return on `amount` deposited into plan g now,
// pro rata to the time left in the plan.
func reserveReward(g *Goal, amount int64, now time.Time) {
	if g.Plan == 0 {
		return
	}
	term := g.UnlockAt.Sub(g.CreatedAt)
	left := g.UnlockAt.Sub(now)
	if left <= 0 || term <= 0 {
		return
	}
	// reward = amount × rate × left / term, computed without overflow.
	r := int64(mulDiv(uint64(amount), uint64(g.RateBps), 10_000))
	r = int64(mulDiv(uint64(r), uint64(left/time.Second), uint64(term/time.Second)))
	if r > rewardPool {
		max := int64(0)
		if g.RateBps > 0 {
			max = int64(mulDiv(uint64(rewardPool), 10_000, uint64(g.RateBps)))
		}
		panic("the reward pool can't cover this deposit right now: the most you can add is " + fmtGnot(max))
	}
	rewardPool -= r
	rewardReserved += r
	g.Reward += r
}

// settlePlanReward releases g's reserved return: paid out if kept, back to
// the pool if broken. It returns the amount paid to the saver.
func settlePlanReward(g *Goal, kept bool) int64 {
	r := g.Reward
	if r == 0 {
		return 0
	}
	rewardReserved -= r
	if kept {
		rewardPaid += r
		return r
	}
	rewardPool += r
	g.RewardForfeit = r
	g.Reward = 0
	return 0
}

func assertAdmin(caller address) {
	if caller != admin {
		panic("only the Uhodl admin can do that")
	}
}
