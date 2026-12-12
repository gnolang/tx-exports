package hireling

import (
	"chain"
	"chain/banker"
	"math"
	"math/bits"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// maxActivatePerCall bounds the work of one Activate call. The call keeps the
// frozen signature, so callers repeat it until nothing is left to move.
const maxActivatePerCall = 50

// Position is a voucher's position in the Active pool of one target. The
// voucher holds shares; the reward debt follows the MasterChef pattern.
type Position struct {
	Voucher    address
	Shares     int64
	RewardDebt int64
}

// PendingVouch is a vouch still in warm-up. Its shares live in the Inactive
// pool, where it is already slashable but earns nothing and scores nothing.
type PendingVouch struct {
	Voucher address
	Shares  int64
	Since   int64 // Unix seconds
}

// Stake holds the two voucher pools of one target (PRD 9.3). The Inactive pool
// also takes unbonding funds in v1, so one slash cuts warm-up vouches and
// queued unbonds together.
type Stake struct {
	Active    phl.Pool
	Inactive  phl.Pool
	positions avl.Tree // voucher address string -> *Position
	byShares  avl.Tree // sharesKey(shares, voucher) -> voucher address; one entry per open position
	pending   avl.Tree // zero-padded sequence -> *PendingVouch, oldest first
	nextSeq   uint64
	target    address // the agent or member these pools belong to
}

// getStake returns the pools of target, or nil if nobody ever vouched.
func getStake(target address) *Stake {
	v := stakes.Get(target.String())
	if v == nil {
		return nil
	}
	return v.(*Stake)
}

func ensureStake(target address) *Stake {
	if st := getStake(target); st != nil {
		return st
	}
	st := &Stake{target: target}
	stakes.Set(target.String(), st)
	return st
}

// activeVouchedOf is the value of the Active pool of target.
func activeVouchedOf(target address) int64 {
	st := getStake(target)
	if st == nil {
		return 0
	}
	return st.Active.TotalAmount
}

// sharesKey orders positions by shares: a fixed-width, zero-padded share count,
// then the voucher address, so equal shares are ordered by address and every key
// is unique. Only setShares writes the index.
func sharesKey(shares int64, voucher address) string {
	return seqKey(uint64(shares)) + "/" + voucher.String()
}

// setShares sets the shares of pos and keeps byShares in step: the old key goes,
// the new one comes unless shares is 0 (the position is closing). It is the only
// place that changes Position.Shares of an open position.
func (st *Stake) setShares(pos *Position, shares int64) {
	if shares < 0 {
		panic("hireling: negative shares")
	}
	if pos.Shares > 0 {
		st.byShares.Remove(sharesKey(pos.Shares, pos.Voucher))
	}
	pos.Shares = shares
	if shares > 0 {
		st.byShares.Set(sharesKey(shares, pos.Voucher), pos.Voucher)
	}
}

// diverseVouchersOf is N for the trust score: the number of vouchers whose
// total active stake in target is at least DiversityThreshold (issue #19 U8).
// The count stops at DiversityCap because the score never uses more.
//
// All positions share one price, so more shares never means less value, and a
// slash moves the price, not the order. It therefore reads byShares from the
// largest position and stops at the first one below the threshold or after
// DiversityCap hits: at most DiversityCap+1 entries, whatever the number of
// positions.
func diverseVouchersOf(target address) int {
	st := getStake(target)
	if st == nil {
		return 0
	}
	n := 0
	st.byShares.ReverseIterate("", "", func(key string, value any) bool {
		pos := st.positions.Get(value.(address).String()).(*Position)
		if st.Active.ValueOf(pos.Shares) < phl.DiversityThreshold {
			return true // every later position is worth no more
		}
		n++
		return n >= phl.DiversityCap
	})
	return n
}

// pendingRewardOf is the reward voucher has earned in target and not yet
// credited.
func pendingRewardOf(target, voucher address) int64 {
	st := getStake(target)
	if st == nil {
		return 0
	}
	v := st.positions.Get(voucher.String())
	if v == nil {
		return 0
	}
	pos := v.(*Position)
	return st.Active.PendingReward(pos.Shares, pos.RewardDebt)
}

// balanceOf is the claimable ugnot credited to who (pull ledger).
func balanceOf(who address) int64 {
	v := balances.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Vouch locks the send behind target. It sits in the Inactive pool, slashable
// at once, until VouchWarmup has passed and Activate moves it to the Active
// pool. Only an Active profile that the caller does not own can be vouched.
func Vouch(cur realm, target address) {
	caller := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())
	rejectCouncil(caller)

	if amount < phl.MinVouch {
		panic("hireling: vouch below minimum")
	}
	p := getProfile(target)
	if p == nil {
		panic("hireling: unknown profile")
	}
	if p.Status != StatusActive {
		panic("hireling: profile is not active")
	}
	if p.Owner == caller || target == caller {
		panic("hireling: owner cannot vouch own profile")
	}

	st := ensureStake(target)
	shares := st.Inactive.Deposit(amount) // aborts on overflow before any other write
	st.pending.Set(seqKey(st.nextSeq), &PendingVouch{
		Voucher: caller,
		Shares:  shares,
		Since:   time.Now().Unix(),
	})
	st.nextSeq++
	addStakeIn(target, caller, 1) // the warm-up entry
	chain.Emit("Vouched",
		"target", target.String(),
		"voucher", caller.String(),
		"amount", strconv.FormatInt(amount, 10))
}

// Activate moves every vouch of target that has passed VouchWarmup into the
// Active pool. Anyone may call it; it only ever moves a voucher's own value
// into that voucher's own position.
// At most maxActivatePerCall vouches move per call; call again for the rest.
func Activate(cur realm, target address) {
	rejectSend()
	if getProfile(target) == nil {
		panic("hireling: unknown profile")
	}
	st := getStake(target)
	if st == nil {
		return
	}

	// Entries are in time order, so the first one still warming up (or the cap)
	// ends the scan. Collect first: the tree must not change while it is iterated.
	now := time.Now().Unix()
	var keys []string
	var matured []*PendingVouch
	st.pending.Iterate("", "", func(key string, value any) bool {
		pv := value.(*PendingVouch)
		if now < pv.Since+phl.VouchWarmup || len(keys) >= maxActivatePerCall {
			return true
		}
		keys = append(keys, key)
		matured = append(matured, pv)
		return false
	})

	for i, pv := range matured {
		st.pending.Remove(keys[i])
		value := st.Inactive.Withdraw(pv.Shares) // value after any slash
		if value > 0 {
			st.addToPosition(pv.Voucher, value) // counts +1 only for a new position
		}
		addStakeIn(target, pv.Voucher, -1) // the warm-up entry is gone, even at value 0
		if value <= 0 {
			continue
		}
		chain.Emit("VouchActivated",
			"target", target.String(),
			"voucher", pv.Voucher.String(),
			"amount", strconv.FormatInt(value, 10))
	}
}

// addToPosition deposits value into the Active pool for voucher. Rewards the
// position has earned so far are credited first, so that raising the share
// count never pays them again or loses them.
func (st *Stake) addToPosition(voucher address, value int64) {
	var pos *Position
	if v := st.positions.Get(voucher.String()); v != nil {
		pos = v.(*Position)
		if reward := st.Active.PendingReward(pos.Shares, pos.RewardDebt); reward > 0 {
			creditBalance(voucher, reward)
		}
	} else {
		pos = &Position{Voucher: voucher}
		st.positions.Set(voucher.String(), pos)
		st.openPosition(voucher)
	}
	st.setShares(pos, pos.Shares+st.Active.Deposit(value))
	pos.RewardDebt = st.Active.RewardDebt(pos.Shares)
}

// seqKey is a fixed-width decimal key, so avl order is insertion order.
func seqKey(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// Seam functions for job.gno and dispute.gno (issue #19 U9). They are not
// crossing: the caller has already authenticated everything.

// addVoucherReward adds the vouchers' share of a fee to target's Active pool.
// With no active shares it goes to the Treasury instead, so job.gno can pass
// the full voucher share unconditionally (decided for #12).
func addVoucherReward(target address, amount int64) {
	if amount < 0 {
		panic("hireling: negative reward")
	}
	if amount == 0 {
		return
	}
	st := getStake(target)
	if st == nil || st.Active.TotalShares == 0 {
		addTreasury(amount)
		return
	}
	st.Active.AddReward(amount)
}

// slashVouchers cuts both pools of target (warm-up vouches and queued unbonds
// included) by min(10%, JobCollateral(price)) and returns the total removed. It
// does not touch the Treasury: the caller routes removed to addTreasury, so the
// Treasury grows by exactly what the pools lost.
func slashVouchers(target address, price int64) (removed int64) {
	st := getStake(target)
	if st == nil {
		return 0
	}
	return phl.SlashVouchers(&st.Active, &st.Inactive, price)
}

// creditBalance adds amount to the claimable balance of who. Withdraw (v1) is
// the only function that pays it out.
func creditBalance(who address, amount int64) {
	if amount < 0 {
		panic("hireling: negative credit")
	}
	if amount == 0 {
		return
	}
	have := balanceOf(who)
	if have > math.MaxInt64-amount {
		panic("hireling: balance overflow")
	}
	balances.Set(who.String(), have+amount)
}

// addTreasury adds amount to the Guild Treasury. Nothing reduces it.
func addTreasury(amount int64) {
	if amount < 0 {
		panic("hireling: negative treasury amount")
	}
	if treasury > math.MaxInt64-amount {
		panic("hireling: treasury overflow")
	}
	treasury += amount
}

// Open stake entries per target and voucher, for hasStakeIn (issue #26).
//
// The counter holds one unit for every warm-up vouch, one for the position in
// the Active pool, and one for every unbond entry that is not yet paid. A unit
// leaves only when its entry is gone, even if its value rounded to 0. Moving a
// warm-up vouch into a position, or a position into an unbond entry, adds the
// new unit before the old one leaves in the same call, so the count never
// drops to 0 in between.

func stakeInKey(target, voucher address) string {
	return target.String() + "/" + voucher.String()
}

// addStakeIn changes the open-entry count of voucher in target by delta and
// drops the key when it reaches 0.
func addStakeIn(target, voucher address, delta int64) {
	key := stakeInKey(target, voucher)
	var have int64
	if v := stakeIn.Get(key); v != nil {
		have = v.(int64)
	}
	have += delta
	if have < 0 {
		panic("hireling: stake entry count below zero")
	}
	if have == 0 {
		stakeIn.Remove(key)
		return
	}
	stakeIn.Set(key, have)
}

// hasStakeIn reports whether voucher has any stake in target: in warm-up, in
// the Active pool or waiting in the unbond queue. It is O(1): OpenDispute uses
// it to exclude jurors that have a stake in the disputed agent.
func hasStakeIn(target, voucher address) bool {
	return stakeIn.Has(stakeInKey(target, voucher))
}

// voucherIndex lists the targets in which a voucher holds a position, so that
// Withdraw can harvest rewards without a scan of every position. cursor is the
// last target harvested; the next call continues after it.
type voucherIndex struct {
	targets avl.Tree // target address string -> true
	cursor  string
}

// openPosition records a new position of voucher in st: the counter, and the
// voucher's index.
func (st *Stake) openPosition(voucher address) {
	addStakeIn(st.target, voucher, 1)
	var idx *voucherIndex
	if v := vouchedBy.Get(voucher.String()); v != nil {
		idx = v.(*voucherIndex)
	} else {
		idx = &voucherIndex{}
		vouchedBy.Set(voucher.String(), idx)
	}
	idx.targets.Set(st.target.String(), true)
}

// closePosition removes the position of voucher in st (all shares burned).
func (st *Stake) closePosition(voucher address) {
	st.positions.Remove(voucher.String())
	addStakeIn(st.target, voucher, -1)
	if v := vouchedBy.Get(voucher.String()); v != nil {
		idx := v.(*voucherIndex)
		idx.targets.Remove(st.target.String())
		if idx.targets.Size() == 0 {
			vouchedBy.Remove(voucher.String())
		}
	}
}

// Unbond queue limits. maxWithdrawPerCall bounds the entries paid and the
// positions harvested by one Withdraw; maxQueuePerUser bounds the open entries
// of one address, so the scan for ready entries stays bounded.
const (
	maxWithdrawPerCall = 50
	maxQueuePerUser    = 100
)

// Unbond is one queued request (PRD 9.2). A voucher entry holds Shares of the
// target's Inactive pool, so every voucher slash cuts it, and records the
// Watermark. An owner entry holds Amount ugnot of free self-stake that already
// left Self.Stake; it is not slashable.
type Unbond struct {
	Who, Agent address
	Shares     int64  // voucher: shares of the Inactive pool, valued at payout
	Amount     int64  // owner: ugnot
	Watermark  uint64 // voucher: Profile.AcceptSeq at request time
	UnlockAt   int64  // Unix seconds
	Owner      bool   // true for an owner entry
}

// unbondQueue is the open entries of one address in request order.
type unbondQueue struct {
	entries avl.Tree // seqKey -> *Unbond
	next    uint64
}

func getQueue(who address) *unbondQueue {
	v := unbonds.Get(who.String())
	if v == nil {
		return nil
	}
	return v.(*unbondQueue)
}

// enqueueUnbond appends e to the queue of e.Who, which must have room.
func enqueueUnbond(e *Unbond) {
	q := getQueue(e.Who)
	if q == nil {
		q = &unbondQueue{}
		unbonds.Set(e.Who.String(), q)
	}
	q.entries.Set(seqKey(q.next), e)
	q.next++
}

func queueFull(who address) bool {
	q := getQueue(who)
	return q != nil && q.entries.Size() >= maxQueuePerUser
}

// oldestOpenSeq returns the sequence number of the oldest accepted job of p
// that is not closed. OpenJobs keys are seqKey(AcceptSeq), so the first key is
// the oldest.
func oldestOpenSeq(p *Profile) (seq uint64, ok bool) {
	p.OpenJobs.Iterate("", "", func(key string, value any) bool {
		n, err := strconv.ParseUint(key, 10, 64)
		if err != nil {
			panic("hireling: bad open job key")
		}
		seq, ok = n, true
		return true
	})
	return seq, ok
}

// entryReady reports whether e may be paid now (PRD F2, 5.2 #27). A voucher
// waits for UnbondDelay and for every job accepted before the request; a ban
// removes the delay, not the watermark. An owner entry waits for the delay
// only, because its stake was free when it left.
func entryReady(e *Unbond, now int64) bool {
	if e.Owner {
		return phl.CanExit(now, e.UnlockAt, 0, false, 0)
	}
	p := getProfile(e.Agent)
	if p == nil {
		panic("hireling: unbond entry without profile")
	}
	unlockAt := e.UnlockAt
	if p.Status == StatusBanned {
		unlockAt = 0
	}
	oldest, hasOpen := oldestOpenSeq(p)
	return phl.CanExit(now, unlockAt, e.Watermark, hasOpen, oldest)
}

// RequestUnbond queues amount ugnot of the caller's stake in target for
// withdrawal after UnbondDelay. It also works during a dispute (PRD 5.2 #34):
// there is no freeze, the stake stays slashable until paid, and a voucher waits
// only for the jobs accepted before the request.
//
// A voucher moves value from the Active pool (the score drops at once) into
// the Inactive pool, where it stays slashable until Withdraw pays it. The
// entry records the agent's latest accepted-job sequence number, and is paid
// only after every job up to it has closed. A partial unbond must leave 0 or at
// least MinVouch of position value.
//
// The owner of target (for a member, the member itself) can only take free
// self-stake: it leaves Self.Stake now and is no longer slashable. If the stake
// then falls below the required minimum, the profile becomes Inactive.
func RequestUnbond(cur realm, target address, amount int64) {
	rejectSend()
	caller := cur.Previous().Address()

	if amount < 0 {
		panic("hireling: unbond amount must be positive")
	}
	p := getProfile(target)
	if p == nil {
		panic("hireling: unknown profile")
	}
	if amount == 0 {
		// Only a voucher position whose value rounded to 0 may exit this way.
		exitZeroPosition(caller, p)
		return
	}
	if queueFull(caller) {
		panic("hireling: unbond queue full")
	}
	unlockAt := time.Now().Unix() + phl.UnbondDelay

	if caller == p.Owner {
		requestOwnerUnbond(p, amount, unlockAt)
	} else {
		requestVoucherUnbond(caller, p, amount, unlockAt)
	}
	chain.Emit("UnbondRequested",
		"target", target.String(),
		"who", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"unlockAt", strconv.FormatInt(unlockAt, 10))
}

// exitZeroPosition closes a voucher position whose value rounded to 0 while it
// still holds shares (after slashes), so it cannot stay forever as a
// hasStakeIn unit. It burns the shares, credits any pending reward first, and
// queues nothing, because there is nothing to pay. Any other position needs a
// positive amount.
func exitZeroPosition(voucher address, p *Profile) {
	st := getStake(p.Addr)
	if st == nil {
		panic("hireling: no position to unbond")
	}
	v := st.positions.Get(voucher.String())
	if v == nil {
		panic("hireling: no position to unbond")
	}
	pos := v.(*Position)
	if st.Active.ValueOf(pos.Shares) != 0 {
		panic("hireling: unbond amount must be positive")
	}
	if reward := st.Active.PendingReward(pos.Shares, pos.RewardDebt); reward > 0 {
		creditBalance(voucher, reward)
	}
	st.Active.Withdraw(pos.Shares)
	st.setShares(pos, 0)
	st.closePosition(voucher)
}

func requestVoucherUnbond(voucher address, p *Profile, amount, unlockAt int64) {
	st := getStake(p.Addr)
	if st == nil {
		panic("hireling: no position to unbond")
	}
	v := st.positions.Get(voucher.String())
	if v == nil {
		panic("hireling: no position to unbond")
	}
	pos := v.(*Position)
	value := st.Active.ValueOf(pos.Shares)
	if amount > value {
		panic("hireling: unbond exceeds position")
	}

	// Shares to burn: the whole position for a full exit, else rounded up so
	// the pool never loses value to rounding.
	burn := pos.Shares
	if amount < value {
		burn = sharesCeil(amount, st.Active.TotalShares, st.Active.TotalAmount)
		if burn > pos.Shares {
			burn = pos.Shares
		}
	}
	// The rule is measured on a copy, before anything changes: what the
	// position is worth once the shares are burned.
	after := st.Active
	after.Withdraw(burn)
	if left := after.ValueOf(pos.Shares - burn); left != 0 && left < phl.MinVouch {
		panic("hireling: unbond would leave less than the minimum vouch")
	}

	// Checks done. Credit what the position has earned first, because the share
	// count is about to change.
	if reward := st.Active.PendingReward(pos.Shares, pos.RewardDebt); reward > 0 {
		creditBalance(voucher, reward)
	}
	moved := st.Active.Withdraw(burn)
	st.setShares(pos, pos.Shares-burn)
	if pos.Shares > 0 && st.Active.ValueOf(pos.Shares) == 0 {
		// The rest is worth nothing: burn it too, so a position of value 0 does
		// not stay open and keep counting in hasStakeIn. It yields 0 ugnot.
		st.Active.Withdraw(pos.Shares)
		st.setShares(pos, 0)
	}
	shares := st.Inactive.Deposit(moved)
	enqueueUnbond(&Unbond{
		Who:       voucher,
		Agent:     p.Addr,
		Shares:    shares,
		Watermark: p.AcceptSeq,
		UnlockAt:  unlockAt,
	})
	addStakeIn(p.Addr, voucher, 1) // the unbond entry, before the position may leave
	if pos.Shares == 0 {
		st.closePosition(voucher)
	} else {
		pos.RewardDebt = st.Active.RewardDebt(pos.Shares)
	}
}

func requestOwnerUnbond(p *Profile, amount, unlockAt int64) {
	p.Self.TakeFree(amount) // panics if amount > Free(), before any change
	refreshStatus(p)
	// The entry does not count for hasStakeIn: the owner is never a voucher of
	// its own profile and is excluded as a juror anyway.
	enqueueUnbond(&Unbond{Who: p.Owner, Agent: p.Addr, Amount: amount, UnlockAt: unlockAt, Owner: true})
}

// Withdraw pays the caller, in one send: the claimable balance (juror pay,
// refunds), the rewards earned by its positions, and every unbond entry that
// is ready (PRD F2). Entries that are not ready stay queued. At most
// maxWithdrawPerCall entries are paid and maxWithdrawPerCall positions are
// harvested per call; call again for the rest. With nothing to pay it sends no
// coins, but it may still advance the reward-harvest cursor. All state is
// updated before the send.
func Withdraw(cur realm) {
	rejectSend()
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	// Collect first: a tree must not change while it is iterated. The queue
	// holds at most maxQueuePerUser entries, so scanning all of them is bounded
	// even when the first ones are not ready.
	q := getQueue(caller)
	var keys []string
	var ready []*Unbond
	if q != nil {
		q.entries.Iterate("", "", func(key string, value any) bool {
			e := value.(*Unbond)
			if len(keys) >= maxWithdrawPerCall {
				return true
			}
			if entryReady(e, now) {
				keys = append(keys, key)
				ready = append(ready, e)
			}
			return false
		})
	}
	harvested := harvestRewards(caller)
	total := balanceOf(caller)
	hadBalance := total > 0
	if total > math.MaxInt64-harvested {
		panic("hireling: withdraw overflow")
	}
	total += harvested
	if !hadBalance && len(keys) == 0 && harvested == 0 {
		return
	}

	for i, e := range ready {
		q.entries.Remove(keys[i])
		var value int64
		if e.Owner {
			value = e.Amount
		} else {
			st := getStake(e.Agent)
			value = st.Inactive.Withdraw(e.Shares) // value after any slash
			addStakeIn(e.Agent, caller, -1)
		}
		if total > math.MaxInt64-value {
			panic("hireling: withdraw overflow")
		}
		total += value
	}
	if q != nil && q.entries.Size() == 0 {
		unbonds.Remove(caller.String())
	}
	if hadBalance {
		balances.Remove(caller.String())
	}
	if total == 0 {
		return
	}

	chain.Emit("Withdrawn",
		"who", caller.String(),
		"amount", strconv.FormatInt(total, 10))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", total)))
}

// harvestRewards sums and settles the rewards earned by up to
// maxWithdrawPerCall positions of voucher, continuing after the position the
// previous call stopped at, and wraps around at the end. It returns the sum;
// the caller pays it.
func harvestRewards(voucher address) int64 {
	v := vouchedBy.Get(voucher.String())
	if v == nil {
		return 0
	}
	idx := v.(*voucherIndex)
	var visited []string
	var total int64
	visit := func(key string, value any) bool {
		if len(visited) >= maxWithdrawPerCall {
			return true
		}
		visited = append(visited, key)
		return false
	}
	start := ""
	if idx.cursor != "" {
		start = idx.cursor + "\x00" // first key after the cursor
	}
	idx.targets.Iterate(start, "", visit)
	wrapped := len(visited) < maxWithdrawPerCall && start != ""
	if wrapped {
		// Continue from the start for the remaining budget, stopping before the
		// part already visited.
		idx.targets.Iterate("", start, func(key string, value any) bool {
			return visit(key, value)
		})
	}
	for _, key := range visited {
		st := getStake(address(key))
		pv := st.positions.Get(voucher.String())
		if pv == nil {
			continue
		}
		pos := pv.(*Position)
		reward := st.Active.PendingReward(pos.Shares, pos.RewardDebt)
		if reward <= 0 {
			continue
		}
		if total > math.MaxInt64-reward {
			panic("hireling: withdraw overflow")
		}
		total += reward
		pos.RewardDebt = st.Active.RewardDebt(pos.Shares)
	}
	if len(visited) > 0 {
		idx.cursor = visited[len(visited)-1]
	}
	return total
}

// sharesCeil returns ceil(amount * totalShares / totalAmount) with a 128-bit
// intermediate.
func sharesCeil(amount, totalShares, totalAmount int64) int64 {
	if amount < 0 || totalShares < 0 || totalAmount <= 0 {
		panic("hireling: invalid pool arithmetic")
	}
	hi, lo := bits.Mul64(uint64(amount), uint64(totalShares))
	if hi >= uint64(totalAmount) {
		panic("hireling: pool overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(totalAmount))
	if r != 0 {
		q++
	}
	if q > uint64(math.MaxInt64) {
		panic("hireling: pool overflow")
	}
	return int64(q)
}
