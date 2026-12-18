// Product-sum accounting for one side of a bootstrap vault.
//
// The product-sum method follows "Scalable Reward Distribution with
// Compounding Stakes" (Liquity, 2020) and Liquity v1 StabilityPool.sol (MIT
// License, https://github.com/liquity/dev). The parameters (P starting at
// 10^36, rescaling by 10^9, and a floor of one share per side with deposits)
// are our design choices; Liquity v2 also uses them. This code was written from
// docs/VAULT-SPEC.md without reference to the Liquity v2 source. The process is
// recorded in docs/CLEAN-ROOM.md.
//
// The same snapshots measure share-time for the incentive budget (VAULT-SPEC
// D6): next to S, a side keeps T, the product P times the seconds it held, per
// scale. A deposit d with snapshot P_t held d * P / P_t fine units at every
// moment, so its share-time since the snapshot is d times the growth of T
// divided by P_t, and the side's owned inventory times the seconds adds up to
// L, which bounds the sum of the deposits' share-time.

package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// sideMaxScaleGap is the largest scale difference at which a deposit still
// reads a compounded value; older deposits read zero.
const sideMaxScaleGap = 8

// sidePrecision is the starting value of P, 10^36.
func sidePrecision() *uint256.Uint {
	return math.ParseDecimal("1000000000000000000000000000000000000")
}

// sideMinP is the value below which a sale rescales P, 10^27.
func sideMinP() *uint256.Uint {
	return math.ParseDecimal("1000000000000000000000000000")
}

// sideFine is F = 10^36, the fine units per share in which deposits are
// recorded, so settling a deposit never cuts it to whole shares.
func sideFine() *uint256.Uint {
	return math.ParseDecimal("1000000000000000000000000000000000000")
}

// sideScaleFactor is the factor of one rescaling, 10^9.
func sideScaleFactor() *uint256.Uint {
	return math.I64(1_000_000_000)
}

// sideMinOwned is the participation floor of the incentive budget: a side
// takes part when its average owned inventory over the market's life is at
// least 10^18 fine units (10^-18 share).
func sideMinOwned() *uint256.Uint {
	return math.I64(1_000_000_000_000_000_000)
}

// pow10x9 returns 10^(9k).
func pow10x9(k uint64) *uint256.Uint {
	out := uint256.One()
	for i := uint64(0); i < k; i++ {
		out = math.Mul(out, sideScaleFactor())
	}
	return out
}

// vaultSide is one side (YES or NO) of a vault: a pool of one share token whose
// depositors lose shares to sales and earn the collateral paid for them, and
// earn a part of the incentive pot in proportion to their share-time.
type vaultSide struct {
	total      *uint256.Uint   // D, the shares the side holds
	product    *uint256.Uint   // P
	scale      uint64          // current scale
	sums       []*uint256.Uint // S per scale, indexed by scale
	times      []*uint256.Uint // T per scale: P times the seconds it held
	collateral *uint256.Uint   // sale receipts not yet moved to a depositor's pending
	deposits   int             // stakes with a nonzero recorded deposit
	unowned    *uint256.Uint   // U, a lower bound of the shares in D that no deposit owns, in fine units

	ownedTime    *uint256.Uint // L, the owned inventory times the seconds it held, in fine-unit seconds
	awarded      bool          // the pot is fixed; L no longer grows
	pot          *uint256.Uint // the part of the budget awarded to the side at the close
	credited     *uint256.Uint // the part of the pot moved to the stakes' pending
	released     *uint256.Uint // the part of the pot no stake can claim, sent to the treasury
	participants int           // stakes whose part of the pot is not yet realized and may be nonzero
}

// sideStake is one depositor's position on a side.
type sideStake struct {
	amount  *uint256.Uint // d, the deposit when the snapshots were taken, in fine units
	product *uint256.Uint // P_t
	sum     *uint256.Uint // S_t, S[scale_t] at the snapshot
	time    *uint256.Uint // T_t, T[scale_t] at the snapshot
	scale   uint64        // scale_t
	pending *uint256.Uint // collateral moved out of the side and not yet paid out
	// pendingRewards is the incentive component of pending. A nil value with
	// nonzero pending denotes an unattributed position from an older deployment;
	// a view must not invent a split for it. Fresh stakes start at zero.
	pendingRewards *uint256.Uint
	claimed        *uint256.Uint // collateral already claimed out of the gain since the snapshot
	score          *uint256.Uint // share-time up to the snapshot, in fine-unit seconds
	realized       bool          // the stake's part of the pot has been moved to pending
}

func newVaultSide() *vaultSide {
	return &vaultSide{total: zero(), product: sidePrecision(), sums: []*uint256.Uint{zero()},
		times: []*uint256.Uint{zero()}, collateral: zero(), unowned: zero(), ownedTime: zero(),
		pot: zero(), credited: zero(), released: zero()}
}

func newSideStake() *sideStake {
	return &sideStake{amount: zero(), product: sidePrecision(), sum: zero(), time: zero(),
		pending: zero(), pendingRewards: zero(), claimed: zero(), score: zero()}
}

// indexAt returns the entry of a per-scale index for scale k, zero for a scale
// the side has not reached.
func indexAt(index []*uint256.Uint, k uint64) *uint256.Uint {
	if k >= uint64(len(index)) {
		return zero()
	}
	return index[k]
}

// indexGrowth returns the growth of a per-scale index since a snapshot snap
// taken at scale k: the growth at scale k plus the index of each of the next
// sideMaxScaleGap scales, divided by 10^9 per scale. It covers every scale in
// which a deposit can still hold shares.
func indexGrowth(index []*uint256.Uint, k uint64, snap *uint256.Uint) *uint256.Uint {
	g := math.Sub(indexAt(index, k), snap)
	for j := uint64(1); j <= sideMaxScaleGap; j++ {
		g = math.Add(g, math.Div(indexAt(index, k+j), pow10x9(j)))
	}
	return g
}

// sumAt returns S for scale k, zero for a scale the side has not reached.
func (v *vaultSide) sumAt(k uint64) *uint256.Uint {
	return indexAt(v.sums, k)
}

// forSale returns the shares a sale may take: all but one while the side has a
// deposit, none otherwise.
func (v *vaultSide) forSale() *uint256.Uint {
	if v.deposits == 0 || v.total.IsZero() {
		return zero()
	}
	return math.Sub(v.total, uint256.One())
}

// sale records q shares leaving the side and e collateral arriving for them.
func (v *vaultSide) sale(q, e *uint256.Uint) {
	if q.IsZero() {
		errors.Fail(errors.Validation, "vault sale of zero shares")
	}
	if q.Gt(v.forSale()) {
		errors.Fail(errors.Validation, "vault sale exceeds the shares for sale")
	}
	v.sums[v.scale] = math.Add(v.sums[v.scale], math.MulDiv(v.product, e, v.total))
	v.collateral = math.Add(v.collateral, e)
	num := math.Mul(v.product, math.Sub(v.total, q))
	for math.Div(num, v.total).Lt(sideMinP()) {
		num = math.Mul(num, sideScaleFactor())
		v.scale++
		v.sums = append(v.sums, zero())
		v.times = append(v.times, zero())
	}
	v.product = math.Div(num, v.total)
	if v.product.IsZero() {
		errors.Fail(errors.State, "vault product reached zero")
	}
	v.unowned = math.MulDiv(v.unowned, math.Sub(v.total, q), v.total)
	v.total = math.Sub(v.total, q)
}

// advance adds dt seconds of the side's present state to its time totals: the
// owned inventory times dt to L and P times dt to T of the current scale. The
// vault advances both sides before any change of either (budget.gno), so every
// interval counts the inventory and the product that held during it. An empty
// side adds nothing to L. Time cannot be added once the pot is awarded.
func (v *vaultSide) advance(dt int64) {
	if dt < 0 {
		errors.Fail(errors.Validation, "negative vault time")
	}
	if dt == 0 {
		return
	}
	if v.awarded {
		errors.Fail(errors.State, "vault time after the award")
	}
	seconds := math.I64(dt)
	v.ownedTime = math.Add(v.ownedTime, math.Mul(v.owned(), seconds))
	v.times[v.scale] = math.Add(v.times[v.scale], math.Mul(v.product, seconds))
}

// exposure returns L, the side's owned inventory times the seconds it held
// over the market's life, in fine-unit seconds. A side reset keeps it.
func (v *vaultSide) exposure() *uint256.Uint {
	return v.ownedTime.Clone()
}

// score returns the stake's share-time over the market's life, in fine-unit
// seconds: the score saved at its snapshot plus floor(d * growth of T / P_t)
// since then, with the growth of T normalized as G. The sum over all stakes is
// at most L.
func (v *vaultSide) score(st *sideStake) *uint256.Uint {
	return v.scoreAfter(st, 0)
}

// scoreAfter returns the stake's score as it would read after dt more seconds
// of the side's present state, without changing the side: views read
// share-time up to the block time with it. The extra time adds P * dt to T of
// the current scale, which the stake reads like the rest of that entry.
func (v *vaultSide) scoreAfter(st *sideStake, dt int64) *uint256.Uint {
	if st.amount.IsZero() {
		return st.score.Clone()
	}
	g := indexGrowth(v.times, st.scale, st.time)
	k := v.scale - st.scale
	if dt > 0 && k <= sideMaxScaleGap {
		t := v.times[v.scale]
		later := math.Add(t, math.Mul(v.product, math.I64(dt)))
		g = math.Add(g, math.Sub(math.Div(later, pow10x9(k)), math.Div(t, pow10x9(k))))
	}
	return math.Add(st.score, math.MulDiv(st.amount, g, st.product))
}

// award fixes the side's pot at the close. Each stake's part follows from its
// score and L alone; nothing is weighted here.
func (v *vaultSide) award(amount *uint256.Uint) {
	if v.awarded {
		errors.Fail(errors.State, "the vault side already has its award")
	}
	v.pot = amount.Clone()
	v.awarded = true
}

// sideAward is what the rewards of a side are divided by: its pot and its L,
// and the seconds of the side's present state that a freeze would still add
// to L and to the stakes' scores before fixing them (awards, budget.gno).
type sideAward struct {
	pot      *uint256.Uint
	exposure *uint256.Uint
	dt       int64
}

// exposureAfter returns L as it would read after dt more seconds of the side's
// present state, without changing the side.
func (v *vaultSide) exposureAfter(dt int64) *uint256.Uint {
	if dt <= 0 {
		return v.ownedTime.Clone()
	}
	return math.Add(v.ownedTime, math.Mul(v.owned(), math.I64(dt)))
}

// rewardIn returns the stake's part of the award a that is not yet in its
// pending collateral: floor(pot * score / L), with the score the stake has
// after the award's seconds. A realized stake has no part left.
func (v *vaultSide) rewardIn(st *sideStake, a sideAward) *uint256.Uint {
	if st.realized || a.pot.IsZero() || a.exposure.IsZero() {
		return zero()
	}
	return math.MulDiv(a.pot, v.scoreAfter(st, a.dt), a.exposure)
}

// reward returns the stake's part of the side's pot that is not yet in its
// pending collateral: floor(pot * score / L) once the side has its award, and
// zero before the award and after the realization.
func (v *vaultSide) reward(st *sideStake) *uint256.Uint {
	if !v.awarded {
		return zero()
	}
	return v.rewardIn(st, sideAward{pot: v.pot, exposure: v.ownedTime})
}

// budgetRemaining returns the part of the pot the side still holds: awarded,
// not moved to a stake's pending collateral and not released to the treasury.
// It is zero before the award.
func (v *vaultSide) budgetRemaining() *uint256.Uint {
	return math.Sub(math.Sub(v.pot, v.credited), v.released)
}

// residual returns the part of the pot that no stake can claim any more: what
// the side still holds once every participant has realized its part, and zero
// while one has not.
func (v *vaultSide) residual() *uint256.Uint {
	if !v.awarded || v.participants > 0 {
		return zero()
	}
	return v.budgetRemaining()
}

// participates reports whether the stake may still be owed a part of the pot:
// it has a deposit or share-time, and its part is not realized yet.
func (st *sideStake) participates() bool {
	return !st.realized && (!st.amount.IsZero() || !st.score.IsZero())
}

// holds reports whether the stake holds anything for its owner: a deposit,
// pending collateral, or a part of the pot it can still receive. While the
// market trades that is any share-time, which a budget funded later can
// reward; from the close on, a nonzero part of the side's award a that is not
// yet realized.
func (v *vaultSide) holds(st *sideStake, trading bool, a sideAward) bool {
	if !st.amount.IsZero() || !st.pending.IsZero() {
		return true
	}
	if trading {
		return st.participates()
	}
	return !v.rewardIn(st, a).IsZero()
}

// count updates the participant count after a change of the stake, given
// whether it participated before the change.
func (v *vaultSide) count(st *sideStake, was bool) {
	now := st.participates()
	if now && !was {
		v.participants++
	}
	if was && !now {
		v.participants--
	}
}

// realize moves the stake's part of the pot to its pending collateral once the
// side has its award, also when the part is zero, and marks it realized so it
// is never credited again. It reports whether the stake had a part to realize.
func (v *vaultSide) realize(st *sideStake) bool {
	if !v.awarded || !st.participates() {
		return false
	}
	r := v.reward(st)
	st.creditPending(r, true)
	v.credited = math.Add(v.credited, r)
	st.realized = true
	v.count(st, true)
	return true
}

// compounded returns the stake's current deposit in whole shares.
func (v *vaultSide) compounded(st *sideStake) *uint256.Uint {
	return math.Div(v.compoundedFine(st), sideFine())
}

// compoundedFine returns the stake's current deposit in fine units.
func (v *vaultSide) compoundedFine(st *sideStake) *uint256.Uint {
	if st.amount.IsZero() {
		return zero()
	}
	k := v.scale - st.scale
	if k > sideMaxScaleGap {
		return zero()
	}
	return math.Div(math.MulDiv(st.amount, v.product, st.product), pow10x9(k))
}

// gainSum returns G of the stake, the growth of S since its snapshot over the
// scales in which it can still hold shares.
func (v *vaultSide) gainSum(st *sideStake) *uint256.Uint {
	return indexGrowth(v.sums, st.scale, st.sum)
}

// gain returns the collateral the stake earned from sales since its snapshot
// and has not claimed yet, capped at the collateral the side holds for
// depositors.
func (v *vaultSide) gain(st *sideStake) *uint256.Uint {
	if st.amount.IsZero() {
		return zero()
	}
	earned := math.MulDiv(st.amount, v.gainSum(st), math.Mul(st.product, sideFine()))
	return math.Min(math.Sub(earned, st.claimed), v.collateral)
}

// settle moves the stake's unclaimed gain to pending, saves its score, sets its
// deposit to the compounded value and takes fresh snapshots. After the award it
// also realizes the stake's part of the pot. Deposits and withdrawals settle;
// claims do not.
func (v *vaultSide) settle(st *sideStake) {
	was := st.participates()
	g := v.gain(st)
	st.creditPending(g, false)
	v.collateral = math.Sub(v.collateral, g)
	st.score = v.score(st)
	st.amount = v.compoundedFine(st)
	st.product = v.product.Clone()
	st.sum = v.sums[v.scale].Clone()
	st.time = v.times[v.scale].Clone()
	st.scale = v.scale
	st.claimed = zero()
	v.count(st, was)
	v.realize(st)
}

// claim moves the stake's unclaimed gain to pending and records it as claimed,
// and after the award realizes the stake's part of the pot. The deposit, its
// snapshots and the side stay as they are, so the time of a claim changes no
// later payout, and a claim never removes a deposit. It reports whether the
// claim realized a part of the pot, which counts as a claim even when the part
// is zero: that is how a participant with nothing else to claim accounts for
// its score.
func (v *vaultSide) claim(st *sideStake) bool {
	g := v.gain(st)
	st.creditPending(g, false)
	st.claimed = math.Add(st.claimed, g)
	v.collateral = math.Sub(v.collateral, g)
	return v.realize(st)
}

// finish updates the deposit count after a settle and a change of the stake,
// and resets the side when its last deposit leaves.
func (v *vaultSide) finish(st *sideStake, wasActive bool) {
	active := !st.amount.IsZero()
	if active && !wasActive {
		v.deposits++
	}
	if wasActive && !active {
		v.deposits--
		if v.deposits == 0 {
			v.reset()
		}
	}
}

// reset restarts P, the scale, S and T. Shares left in D and collateral left in
// the side are rounding dust that nobody owns, so U becomes D in fine units.
// L, the pot and the stakes' saved scores stay.
func (v *vaultSide) reset() {
	v.product = sidePrecision()
	v.scale = 0
	v.sums = []*uint256.Uint{zero()}
	v.times = []*uint256.Uint{zero()}
	v.unowned = math.Mul(v.total, sideFine())
}

// owned returns D * F - U, the inventory that deposits own, in fine units. It is
// at least the sum of the deposits' compounded values.
func (v *vaultSide) owned() *uint256.Uint {
	return math.Sub(math.Mul(v.total, sideFine()), v.unowned)
}

// deposit settles the stake and adds amount shares to it and to the side.
func (v *vaultSide) deposit(st *sideStake, amount *uint256.Uint) {
	wasActive := !st.amount.IsZero()
	v.settle(st)
	was := st.participates()
	st.amount = math.Add(st.amount, math.Mul(amount, sideFine()))
	v.total = math.Add(v.total, amount)
	v.count(st, was)
	v.finish(st, wasActive)
}

// withdraw settles the stake and removes up to amount whole shares from it and
// from the side. It returns the shares removed, at most the deposit's whole
// shares. A withdrawal of every whole share removes the deposit, and the
// fraction of a share it leaves behind becomes ownerless inventory. The stake
// keeps its score, so it keeps its claim on the pot.
func (v *vaultSide) withdraw(st *sideStake, amount *uint256.Uint) *uint256.Uint {
	wasActive := !st.amount.IsZero()
	v.settle(st)
	was := st.participates()
	whole := math.Div(st.amount, sideFine())
	out := math.Min(amount, whole)
	st.amount = math.Sub(st.amount, math.Mul(out, sideFine()))
	if out.Eq(whole) {
		v.unowned = math.Add(v.unowned, st.amount)
		st.amount = zero()
	}
	v.total = math.Sub(v.total, out)
	v.count(st, was)
	v.finish(st, wasActive)
	return out
}
