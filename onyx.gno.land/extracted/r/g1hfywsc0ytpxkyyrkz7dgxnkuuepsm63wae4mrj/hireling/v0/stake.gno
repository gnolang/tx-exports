package hireling

import (
	"chain"
	"math"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"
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
	pending   avl.Tree // zero-padded sequence -> *PendingVouch, oldest first
	nextSeq   uint64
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
	st := &Stake{}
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

// diverseVouchersOf is N for the trust score: the number of vouchers whose
// total active stake in target is at least DiversityThreshold (issue #19 U8).
// The count stops at DiversityCap because the score never uses more.
func diverseVouchersOf(target address) int {
	st := getStake(target)
	if st == nil {
		return 0
	}
	n := 0
	st.positions.Iterate("", "", func(key string, value any) bool {
		pos := value.(*Position)
		if st.Active.ValueOf(pos.Shares) >= phl.DiversityThreshold {
			n++
		}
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
		if value <= 0 {
			continue
		}
		st.addToPosition(pv.Voucher, value)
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
	}
	pos.Shares += st.Active.Deposit(value)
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
// With no active shares it goes to the Treasury instead.
//
// TODO(#12): where the 15% fallback lives is undecided. The plan's reading is
// implemented here, so job.gno can pass the full voucher share unconditionally.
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
// included) by VoucherSlashBps and returns the total removed. It does not
// touch the Treasury: the caller routes removed to addTreasury, so the
// Treasury grows by exactly what the pools lost.
func slashVouchers(target address) (removed int64) {
	st := getStake(target)
	if st == nil {
		return 0
	}
	removed = st.Active.Slash(phl.VoucherSlashBps)
	removed += st.Inactive.Slash(phl.VoucherSlashBps)
	return removed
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

// RequestUnbond and Withdraw ship in v1 (issue #19 U13).

func RequestUnbond(cur realm, target address, amount int64) {
	panic(notImplemented)
}

func Withdraw(cur realm) {
	panic(notImplemented)
}
