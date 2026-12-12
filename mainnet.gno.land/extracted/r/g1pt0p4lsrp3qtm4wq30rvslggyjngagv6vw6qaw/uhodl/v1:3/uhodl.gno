// Package uhodl is a personal savings vault on Gno.land.
//
// A saver creates a goal ("Laptop: 50 GNOT"), picks a lock period, and saves
// GNOT into it whenever they like. The realm holds the coins and enforces the
// lock: nobody, including the owner, can take the money out before the unlock
// date, except by breaking the lock and paying a penalty.
//
// Every penalty goes into a community pool that is shared, in proportion to
// their savings, by everyone who is still holding a lock. Savers who keep
// their promise collect their share when they withdraw.
package uhodl

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	// UgnotPerGnot is the number of ugnot in one GNOT.
	UgnotPerGnot int64 = 1_000_000
	// MinDeposit is the smallest amount accepted in one deposit (0.1 GNOT).
	MinDeposit int64 = 100_000
	// MinLockDays and MaxLockDays bound the lock period of a goal.
	MinLockDays = 1
	MaxLockDays = 3650
	// MaxTargetGnot bounds a goal's target (also prevents overflow).
	MaxTargetGnot int64 = 1_000_000_000
	// PenaltyBps is the early-break penalty in basis points (1000 = 10%).
	PenaltyBps int64 = 1000
	// MaxNameLen is the maximum length of a goal name, in bytes.
	MaxNameLen = 48

	day = 24 * time.Hour
)

// Status is the lifecycle state of a goal.
type Status int

const (
	Active    Status = iota // saving, coins locked
	Withdrawn               // lock kept, paid out with bonus
	Broken                  // lock broken early, penalty paid
)

func (s Status) String() string {
	switch s {
	case Active:
		return "active"
	case Withdrawn:
		return "kept"
	case Broken:
		return "broken"
	}
	return "unknown"
}

// Goal is one savings goal.
type Goal struct {
	ID        uint64
	Owner     address
	Name      string
	Target    int64 // ugnot
	Balance   int64 // ugnot currently locked
	CreatedAt time.Time
	UnlockAt  time.Time

	Deposits   int // number of deposits by the owner
	Gifts      int // number of deposits by other people
	GiftTotal  int64
	Streak     int // consecutive days with a deposit by the owner
	BestStreak int
	lastDay    int64 // unix day of the owner's last deposit

	Status   Status
	ClosedAt time.Time
	PaidOut  int64 // principal returned at close
	Bonus    int64 // pool bonus paid at close
	Penalty  int64 // penalty paid when broken
	Forfeit  int64 // bonus forfeited when broken

	Plan          int   // 30, 60 or 90 for a savings plan; 0 for a free goal
	RateBps       int64 // plan return for the whole term, in basis points
	Reward        int64 // plan return reserved for this goal, in ugnot
	RewardForfeit int64 // plan return given back when broken early

	accrued    int64  // bonus settled so far, owed at withdrawal
	rewardDebt uint64 // pool accounting, see pool.gno
	weight     int64  // pool weight in milli-GNOT-days, see pool.gno
}

var (
	goals   = avl.NewTree() // goalKey(id) -> *Goal
	byOwner = avl.NewTree() // owner -> []uint64
	nextID  uint64

	// statistics
	activeCount    int   // goals still active
	totalSaved     int64 // all deposits ever
	keptCount      int
	brokenCount    int
	totalBonusPaid int64
)

// CreateGoal opens a new savings goal for the caller and returns its id.
// targetGnot is in whole GNOT; lockDays is how long the coins stay locked.
// Any ugnot sent with the call is saved into the goal right away.
// Free goals earn a share of penalties but no fixed return: see StartPlan.
func CreateGoal(cur realm, name string, targetGnot int64, lockDays int) uint64 {
	caller := userCaller(cur)
	sent := sentUgnot()
	if targetGnot <= 0 || targetGnot > MaxTargetGnot {
		panic("target must be between 1 and " + strconv.FormatInt(MaxTargetGnot, 10) + " GNOT")
	}
	g := newGoal(caller, name, targetGnot, lockDays)
	if sent > 0 {
		addDeposit(g, caller, sent, g.CreatedAt)
	}
	return g.ID
}

func newGoal(owner address, name string, targetGnot int64, lockDays int) *Goal {
	name = strings.TrimSpace(name)
	if err := validateName(name); err != "" {
		panic(err)
	}
	if lockDays < MinLockDays || lockDays > MaxLockDays {
		panic("lock must be between " + strconv.Itoa(MinLockDays) + " and " + strconv.Itoa(MaxLockDays) + " days")
	}
	now := time.Now()
	nextID++
	g := &Goal{
		ID:        nextID,
		Owner:     owner,
		Name:      name,
		Target:    targetGnot * UgnotPerGnot,
		CreatedAt: now,
		UnlockAt:  now.Add(time.Duration(lockDays) * day),
		lastDay:   -2,
		Status:    Active,
	}
	trackOpen(owner, g.ID)
	goals.Set(goalKey(g.ID), g)
	activeCount++
	byOwner.Set(owner.String(), append(ownerGoals(owner), g.ID))
	return g
}

// Deposit saves the ugnot sent with the call into goal id. Anyone can top up
// any active goal (a gift); only the owner's deposits count for the streak.
func Deposit(cur realm, id uint64) {
	caller := userCaller(cur)
	sent := sentUgnot()
	if sent == 0 {
		panic("send some GNOT with this call to save it")
	}
	g := mustGetGoal(id)
	if g.Status != Active {
		panic("this goal is closed")
	}
	now := time.Now()
	if !now.Before(g.UnlockAt) {
		panic("this goal is already unlocked: withdraw it or start a new goal")
	}
	addDeposit(g, caller, sent, now)
}

// Withdraw pays out a goal whose lock has ended: the full balance plus the
// owner's share of the community pool. Only the owner can withdraw.
func Withdraw(cur realm, id uint64) {
	caller := userCaller(cur)
	g := mustGetGoal(id)
	assertOwner(g, caller)
	if g.Status != Active {
		panic("this goal is closed")
	}
	now := time.Now()
	if now.Before(g.UnlockAt) {
		panic("still locked until " + fmtDate(g.UnlockAt) + ": use BreakEarly to exit now with a 10% penalty")
	}

	bonus := settle(g)
	takeFromReserve(bonus)
	reward := settlePlanReward(g, true)
	principal := g.Balance
	removeShares(g.Balance)
	removeWeight(g)

	g.Balance = 0
	g.accrued = 0
	g.Status = Withdrawn
	g.ClosedAt = now
	g.PaidOut = principal
	g.Bonus = bonus
	keptCount++
	activeCount--
	totalBonusPaid += bonus
	trackClose(g, principal, true)

	pay(cur, g.Owner, principal+bonus+reward)
}

// BreakEarly lets the owner take their money out before the unlock date.
// A 10% penalty is kept, and any pool bonus earned so far is forfeited; both
// are shared among the savers who are still holding their locks.
func BreakEarly(cur realm, id uint64) {
	caller := userCaller(cur)
	g := mustGetGoal(id)
	assertOwner(g, caller)
	if g.Status != Active {
		panic("this goal is closed")
	}
	now := time.Now()
	if !now.Before(g.UnlockAt) {
		panic("the lock has ended: use Withdraw to collect everything with no penalty")
	}

	forfeit := settle(g)
	takeFromReserve(forfeit)
	settlePlanReward(g, false)
	principal := g.Balance
	penalty := principal * PenaltyBps / 10_000
	removeShares(principal)
	removeWeight(g)
	totalPenalties += penalty

	g.Balance = 0
	g.accrued = 0
	g.Status = Broken
	g.ClosedAt = now
	g.PaidOut = principal - penalty
	g.Penalty = penalty
	g.Forfeit = forfeit
	brokenCount++
	activeCount--
	trackClose(g, principal, false)

	// Shares are removed first, so the breaker gets nothing back from the pool.
	// A plan's penalty refills the reward pool that pays plan returns; a free
	// goal's penalty is shared with the savers who keep their locks.
	if g.Plan != 0 {
		rewardPool += penalty
		rewardRefilled += penalty
		distribute(forfeit)
	} else {
		distribute(penalty + forfeit)
	}

	pay(cur, g.Owner, principal-penalty)
}

// ExtendLock pushes the unlock date of an active goal further out. A lock can
// only ever get longer, never shorter.
func ExtendLock(cur realm, id uint64, extraDays int) {
	caller := userCaller(cur)
	g := mustGetGoal(id)
	assertOwner(g, caller)
	if g.Status != Active {
		panic("this goal is closed")
	}
	if g.Plan != 0 {
		panic("plans have a fixed term")
	}
	if extraDays < 1 || extraDays > MaxLockDays {
		panic("extraDays must be between 1 and " + strconv.Itoa(MaxLockDays))
	}
	newUnlock := g.UnlockAt.Add(time.Duration(extraDays) * day)
	if newUnlock.Sub(time.Now()) > time.Duration(MaxLockDays)*day {
		panic("a lock cannot end more than " + strconv.Itoa(MaxLockDays) + " days from now")
	}
	// The days added from now on are a new promise on the whole balance, so
	// they add weight. Days already in the past add nothing.
	now := time.Now()
	var before int64
	if now.Before(g.UnlockAt) {
		before = daysUntil(g.UnlockAt, now)
	}
	if after := daysUntil(newUnlock, now); after > before {
		settle(g)
		addWeight(g, weightFor(g.Balance, after-before))
	}
	g.UnlockAt = newUnlock
}

// daysUntil returns the whole days from now to t, rounded up (at least 1).
func daysUntil(t, now time.Time) int64 {
	d := int64((t.Sub(now) + day - 1) / day)
	if d < 1 {
		d = 1
	}
	return d
}

// --- read-only helpers, usable by other realms ---

// GetGoal returns a copy of goal id.
func GetGoal(id uint64) Goal {
	return *mustGetGoal(id)
}

// TotalLocked returns the ugnot locked in all active goals.
func TotalLocked() int64 {
	return totalShares
}

// GoalBalance returns the locked balance of goal id in ugnot.
func GoalBalance(id uint64) int64 {
	return mustGetGoal(id).Balance
}

// PendingBonus returns the pool bonus goal id would receive if withdrawn now.
func PendingBonus(id uint64) int64 {
	g := mustGetGoal(id)
	if g.Status != Active {
		return 0
	}
	return g.accrued + pendingFor(g)
}

// --- internals ---

// userCaller returns the caller, and only accepts direct calls from a user
// wallet. A realm or a `maketx run` script in between could attach coins to
// the transaction without forwarding them here, so OriginSend would describe
// coins this realm never received.
func userCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("Uhodl only accepts direct calls from a wallet")
	}
	return prev.Address()
}

// sentUgnot returns the ugnot attached to the call and rejects other denoms,
// which would otherwise be stuck in the realm forever.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	var amount int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("only ugnot can be saved")
		}
		amount += c.Amount
	}
	if amount < 0 {
		panic("invalid amount")
	}
	return amount
}

func addDeposit(g *Goal, from address, amount int64, now time.Time) {
	if amount < MinDeposit {
		panic("minimum deposit is 0.1 GNOT (100000ugnot)")
	}
	reserveReward(g, amount, now)
	settle(g)
	g.Balance += amount
	addShares(amount)
	addWeight(g, weightFor(amount, daysUntil(g.UnlockAt, now)))
	totalSaved += amount
	held += amount

	if from == g.Owner {
		g.Deposits++
		today := now.Unix() / 86400
		switch {
		case today == g.lastDay:
			// same day, streak unchanged
		case today == g.lastDay+1:
			g.Streak++
		default:
			g.Streak = 1
		}
		g.lastDay = today
		if g.Streak > g.BestStreak {
			g.BestStreak = g.Streak
		}
	} else {
		g.Gifts++
		g.GiftTotal += amount
	}
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	held -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func assertOwner(g *Goal, caller address) {
	if g.Owner != caller {
		panic("only the owner of this goal can do that")
	}
}

func validateName(name string) string {
	if name == "" {
		return "give your goal a name"
	}
	if len(name) > MaxNameLen {
		return "name is too long (max " + strconv.Itoa(MaxNameLen) + " characters)"
	}
	for _, r := range name {
		if r < 32 || r == 127 {
			return "name cannot contain control characters"
		}
	}
	return ""
}

func goalKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func getGoal(id uint64) *Goal {
	v := goals.Get(goalKey(id))
	if v == nil {
		return nil
	}
	return v.(*Goal)
}

func mustGetGoal(id uint64) *Goal {
	g := getGoal(id)
	if g == nil {
		panic("goal " + strconv.FormatUint(id, 10) + " not found")
	}
	return g
}

func ownerGoals(owner address) []uint64 {
	v := byOwner.Get(owner.String())
	if v == nil {
		return nil
	}
	return v.([]uint64)
}
