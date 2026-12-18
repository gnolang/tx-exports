package orderbook

import (
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Level accounting.
//
// A fill takes the same fraction of every position of a level and pays every
// position the same fraction of what the taker gave. The inventory is what
// providers put in (shares for an ask level, collateral for a bid level), and
// the payout is what fills give them (collateral for an ask level, shares for a
// bid level).
//
// A level runs in cycles. A cycle starts when an empty level takes a deposit
// and ends when its inventory reaches zero. The next deposit starts a new cycle
// at once, so a filled level never waits for its old providers. A position of
// an ended cycle is dormant: it holds no inventory, and its payout is fixed by
// the record of its cycle.
//
// A segment is the time between two deposits or withdrawals in a cycle.
// Fills change only the inventory D and the cycle's payout E. A deposit or a
// withdrawal folds the segment into the product P and the sum S: P becomes
// P*D/D_s, the part of a deposit that the segment's fills left, and S grows by
// P*(E-E_s)/D_s, the payout per unit of deposit weighted by P, where D_s and
// E_s are the values at the start of the segment. A position records its
// deposit d with the P and S of its snapshot. It holds d*P/P_d and has earned
// d*(S-S_d)/P_d, both read after folding the open segment the way the next
// deposit or withdrawal would. P starts at 10^45; below 10^36 it is multiplied
// by 10^9 and the scale grows, which keeps its precision under any number of
// partial fills and refills. S is kept per scale.
//
// Rounding. Every value that stands for a provider's share rounds up: a fold
// rounds P and S up, and a position's inventory and gain round up to a fine
// unit (10^-18 of a unit) each time they are read or recorded. Only the whole
// units a provider withdraws or is paid round down, and a view shows what the
// action does. Each rounding of a position adds less than one fine unit.
// The relative error in P from one fold is at most 10^-36. Extra inventory
// recorded at a snapshot can earn payout at the level's rate (below 2*10^4
// shares per coin for a bid at 1 bp), so the payout it adds can reach
// that many fine units. Reads stop at maxScaleGap scales; for deposits below
// 2^63 units and payouts below 2*10^4 per unit of inventory the part left out
// is below one fine unit, and rounding the gain up absorbs it. So while no
// cap binds, a provider never reads or receives less than its exact share in
// whole units, and it reads more only when that share lies within the upward
// margin below a whole unit. Two caps keep the level solvent: a withdrawal
// takes at most the inventory D, and a payment at most the payout the level
// holds unpaid. Claims take no snapshot and fold nothing, so while no cap
// binds, when a provider claims does not change what it receives.
//
// Invoice carry resets at the beginning of a new cycle (invoice.gno).
//
// Leftovers. Payouts are paid in whole units, and the fraction of a unit stays
// with the position. A position that withdraws every whole unit leaves its
// fraction of a unit in the level. When the last position leaves a cycle, the inventory
// still in the level and the payout no position was credited become reserved:
// the realm keeps them, no position takes them, and the level starts a new
// cycle. The same happens to the uncredited payout of an ended cycle once its
// last dormant position has settled.
//
// Limits. A provider whose exact share lies within the upward margin below a
// whole unit can read, withdraw or be paid that unit. If a cap binds, a
// later provider may receive less. A position more than six scales behind the
// level reads no inventory and earns nothing more; for a deposit below 2^63
// units it holds less than 10^-17 fine units by then. A provider that
// withdraws every whole unit gives up its fraction of a unit of inventory, and
// a fraction of a payout unit is paid only once later payouts complete it. A
// bid at 1 bps can pay up to 19999 shares for one unit of collateral, so a
// fill pays less than 2*10^4 per unit of inventory; the sum of one scale then
// stays below 2*10^49 and the growth of a gain below 2.1*10^76, within 256
// bits (about 1.16*10^77).

// maxScaleGap is the largest number of scales a position reads past its own.
// P stays within [10^36, 10^45], so a position 7 scales behind holds less than
// 10^-54 times its deposit d. For a deposit below 2^63 units that is below
// 10^-17 fine units, and the payout it can still earn, at less than 2*10^4 per
// unit of inventory, stays below one fine unit, which the upward rounding of
// a gain absorbs.
const maxScaleGap = 6

// exactScales is the number of later scales a gain weighs exactly. Their
// growth is summed in units of 10^-27, which keeps it within 256 bits; each
// scale after them adds its sum rounded up at that precision.
const exactScales = 3

// fineUnit is the number of fine units per unit of inventory or payout, 10^18.
func fineUnit() *uint256.Uint {
	return math.I64(1_000_000_000_000_000_000)
}

// scaleFactor is the factor of one rescaling, 10^9.
func scaleFactor() *uint256.Uint {
	return math.I64(1_000_000_000)
}

// minProduct is the value below which a fold rescales P, 10^36.
func minProduct() *uint256.Uint {
	return math.Mul(fineUnit(), fineUnit())
}

// startProduct is P at the start of a cycle, 10^45.
func startProduct() *uint256.Uint {
	return math.Mul(minProduct(), scaleFactor())
}

// scalePower returns 10^(9k).
func scalePower(k int) *uint256.Uint {
	out := uint256.One()
	for i := 0; i < k; i++ {
		out = math.Mul(out, scaleFactor())
	}
	return out
}

// cycleSums is what the positions of a cycle read their inventory and payout
// from: the sum of each scale and the product at the start of the open
// segment, the segment's starting depth and payout, and the payout of the
// cycle so far. Sums holds the sum of each scale that is not zero, keyed by
// scale, so a read looks up the few scales it needs and a rescale stores
// nothing.
type cycleSums struct {
	Sums          *avl.Tree // padded scale -> *uint256.Uint
	Scale         int       // the current scale
	Product       *uint256.Uint
	SegmentDepth  *uint256.Uint
	SegmentEarned *uint256.Uint
	Earned        *uint256.Uint
}

// levelAccount is the accounting that an ask pool and a bid pool share.
type levelAccount struct {
	Id                string        // the pool id, which keys the ended cycles
	Inventory         *uint256.Uint // D, the inventory left for takers
	Earned            *uint256.Uint // payout of every fill so far
	Claimed           *uint256.Uint // payout paid to providers so far
	Cycle             int           // number of the current cycle
	Remainder         int64         // ask credit or bid remainder in 1/Bps of a coin
	Providers         int           // positions of the current cycle with a deposit
	Live              *cycleSums    // the current cycle
	Credited          *uint256.Uint // payout of the current cycle credited to positions, in fine units
	ReservedInventory *uint256.Uint // inventory of closed cycles that no position owns
	ReservedPayout    *uint256.Uint // payout of closed cycles no position was credited, in fine units
}

// endedCycle keeps what the dormant positions of an ended cycle still read.
type endedCycle struct {
	Final    *cycleSums
	Open     int           // positions that have not settled the cycle yet
	Credited *uint256.Uint // payout credited to its positions, in fine units
}

// position is one provider's position at a level.
type position struct {
	Amount  *uint256.Uint // d, the deposit at the snapshot, in fine units
	Product *uint256.Uint // P at the snapshot
	Sum     *uint256.Uint // S of the snapshot's scale at the snapshot
	Scale   int           // scale of the snapshot
	Cycle   int           // cycle of the snapshot
	Taken   *uint256.Uint // gain since the snapshot already credited, in fine units
	Accrued *uint256.Uint // payout credited and not paid yet, in fine units
	Paid    *uint256.Uint // payout paid to the provider, in whole units
}

func newPosition() *position {
	return &position{Amount: zero(), Product: startProduct(), Sum: zero(), Taken: zero(),
		Accrued: zero(), Paid: zero()}
}

func newCycleSums() *cycleSums {
	return &cycleSums{Sums: avl.NewTree(), Product: startProduct(), SegmentDepth: zero(),
		SegmentEarned: zero(), Earned: zero()}
}

// sum returns S of scale k at the start of the open segment.
func (s *cycleSums) sum(k int) *uint256.Uint {
	v := s.Sums.Get(padded(k))
	if v == nil {
		return zero()
	}
	return v.(*uint256.Uint)
}

// open starts a segment at depth.
func (s *cycleSums) open(depth *uint256.Uint) {
	s.SegmentDepth = depth.Clone()
	s.SegmentEarned = s.Earned.Clone()
}

// foldView is what folding the open segment would leave: the sum of the
// current scale, the product and the scale after the rescalings.
type foldView struct {
	last    *uint256.Uint
	product *uint256.Uint
	scale   int
}

// view returns what folding the open segment at depth would leave, without
// changing the cycle. The segment's payout adds ceil(P*(E-E_s)/D_s) to the sum
// of the current scale, and P becomes ceil(P*D/D_s), rescaled by 10^9 while it
// is below 10^36. Every read and every fold goes through it, so what a view
// shows is what an action does. A depth of zero folds only the sum.
func (s *cycleSums) view(depth *uint256.Uint) foldView {
	last := s.sum(s.Scale)
	if s.Earned.Eq(s.SegmentEarned) {
		return foldView{last: last, product: s.Product, scale: s.Scale}
	}
	last = math.Add(last, math.MulDivUp(s.Product, math.Sub(s.Earned, s.SegmentEarned),
		s.SegmentDepth))
	if depth.IsZero() {
		return foldView{last: last, product: zero(), scale: s.Scale}
	}
	num := math.Mul(s.Product, depth)
	next := math.MulDivUp(num, uint256.One(), s.SegmentDepth)
	scale := s.Scale
	for next.Lt(minProduct()) {
		num = math.Mul(num, scaleFactor())
		next = math.MulDivUp(num, uint256.One(), s.SegmentDepth)
		scale++
	}
	return foldView{last: last, product: next, scale: scale}
}

// sumAfter returns S of scale k after the fold that v describes. The scales
// a fold adds start at zero.
func (s *cycleSums) sumAfter(v foldView, k int) *uint256.Uint {
	if k == s.Scale {
		return v.last
	}
	if k > s.Scale {
		return zero()
	}
	return s.sum(k)
}

// fold closes the open segment into P and S and opens a new segment at depth,
// the inventory left by the segment's fills.
func (s *cycleSums) fold(depth *uint256.Uint) {
	if !s.Earned.Eq(s.SegmentEarned) {
		v := s.view(depth)
		s.Sums.Set(padded(s.Scale), v.last)
		s.Product = v.product
		s.Scale = v.scale
	}
	s.open(depth)
}

// holding returns the inventory the position holds at depth, in fine units:
// ceil(d*P/(P_d*10^(9*gap))) after the fold, computed as two ceilings, which
// round once; zero past maxScaleGap.
func (s *cycleSums) holding(u *position, depth *uint256.Uint) *uint256.Uint {
	v := s.view(depth)
	gap := v.scale - u.Scale
	if gap > maxScaleGap {
		return zero()
	}
	return math.MulDivUp(math.MulDivUp(u.Amount, v.product, u.Product), uint256.One(),
		scalePower(gap))
}

// gain returns the payout the position earned since its snapshot, in fine
// units: ceil(d*G/P_d), where G is the growth of the folded sums since the
// snapshot over the scales it reads, each later scale divided by 10^9 per
// step. The first exactScales later scales are summed exactly in units of
// 10^-9w, w being the number of them read; each further scale up to
// maxScaleGap adds its sum divided by 10^9 per extra step, rounded up. The
// gain is monotone. At most maxScaleGap+1 sums contribute. The view also
// loads the current scale when it is outside that range.
func (s *cycleSums) gain(u *position, depth *uint256.Uint) *uint256.Uint {
	if u.Amount.IsZero() {
		return zero()
	}
	v := s.view(depth)
	gap := v.scale - u.Scale
	w := gap
	if w > exactScales {
		w = exactScales
	}
	growth := math.Mul(math.Sub(s.sumAfter(v, u.Scale), u.Sum), scalePower(w))
	for j := 1; j <= w; j++ {
		growth = math.Add(growth, math.Mul(s.sumAfter(v, u.Scale+j), scalePower(w-j)))
	}
	for j := exactScales + 1; j <= gap && j <= maxScaleGap; j++ {
		growth = math.Add(growth, math.MulDivUp(s.sumAfter(v, u.Scale+j), uint256.One(),
			scalePower(j-exactScales)))
	}
	return math.MulDivUp(u.Amount, growth, math.Mul(u.Product, scalePower(w)))
}

// padded writes n with ten digits, so keys sort in numeric order.
func padded(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func cycleKey(poolId string, cycle int) string {
	return poolId + "/" + padded(cycle)
}

func newLevelAccount(poolId string) *levelAccount {
	a := &levelAccount{Id: poolId, Inventory: zero(), Earned: zero(), Claimed: zero(),
		ReservedInventory: zero(), ReservedPayout: zero()}
	a.startCycle()
	return a
}

// startCycle moves the level to a new cycle with no positions.
func (a *levelAccount) startCycle() {
	a.Cycle++
	a.Remainder = 0
	a.Providers = 0
	a.Live = newCycleSums()
	a.Credited = zero()
}

// endCycle closes a cycle whose inventory reached zero while positions are
// still in it. They become dormant and read the record kept here.
func (a *levelAccount) endCycle() {
	ended.Set(cycleKey(a.Id, a.Cycle), &endedCycle{Final: a.Live, Open: a.Providers,
		Credited: a.Credited})
	emitBookCycleSnapshot(a.Id, a.Cycle, a.Live, a.Live.Scale)
	a.startCycle()
}

// close ends a cycle that no position is left in. The inventory still in the
// level and the payout no position was credited become reserved.
func (a *levelAccount) close() {
	a.ReservedInventory = math.Add(a.ReservedInventory, a.Inventory)
	a.ReservedPayout = math.Add(a.ReservedPayout,
		math.SubOrZero(math.Mul(a.Live.Earned, fineUnit()), a.Credited))
	a.Inventory = zero()
	a.startCycle()
}

// fill takes q of the inventory from every position in proportion and
// distributes the payout c over them.
func (a *levelAccount) fill(q, c *uint256.Uint) {
	if a.Providers == 0 || q.IsZero() || c.IsZero() || q.Gt(a.Inventory) {
		errors.Fail(errors.State, "level cannot fill this amount")
	}
	a.Inventory = math.Sub(a.Inventory, q)
	a.Earned = math.Add(a.Earned, c)
	a.Live.Earned = math.Add(a.Live.Earned, c)
	if a.Inventory.IsZero() {
		a.endCycle()
	}
}

// current reports whether the position holds a deposit of the current cycle.
func (a *levelAccount) current(u *position) bool {
	return !u.Amount.IsZero() && u.Cycle == a.Cycle
}

// dormant reports whether the position holds a deposit of an ended cycle.
func (a *levelAccount) dormant(u *position) bool {
	return !u.Amount.IsZero() && u.Cycle != a.Cycle
}

func (a *levelAccount) endedOf(u *position) *endedCycle {
	v := ended.Get(cycleKey(a.Id, u.Cycle))
	if v == nil {
		errors.Fail(errors.State, "ended cycle record is missing")
	}
	return v.(*endedCycle)
}

// remaining returns the inventory the position holds, in fine units.
func (a *levelAccount) remaining(u *position) *uint256.Uint {
	if !a.current(u) {
		return zero()
	}
	return a.Live.holding(u, a.Inventory)
}

// withdrawable returns the whole units of inventory the position can take out,
// at most the level's inventory.
func (a *levelAccount) withdrawable(u *position) *uint256.Uint {
	return math.Min(math.Div(a.remaining(u), fineUnit()), a.Inventory)
}

// newGain returns the position's gain since its last credit and its gain
// since its snapshot. A dormant position reads its cycle's record, folded at a
// depth of zero.
func (a *levelAccount) newGain(u *position) (*uint256.Uint, *uint256.Uint) {
	if u.Amount.IsZero() {
		return zero(), u.Taken
	}
	total := zero()
	if u.Cycle == a.Cycle {
		total = a.Live.gain(u, a.Inventory)
	} else {
		total = a.endedOf(u).Final.gain(u, zero())
	}
	return math.Sub(total, u.Taken), total
}

// credit moves the gain since the position's last credit to its accrued payout
// and counts it against the position's cycle.
func (a *levelAccount) credit(u *position) {
	g, total := a.newGain(u)
	u.Taken = total
	if g.IsZero() {
		return
	}
	u.Accrued = math.Add(u.Accrued, g)
	if u.Cycle == a.Cycle {
		a.Credited = math.Add(a.Credited, g)
		return
	}
	rec := a.endedOf(u)
	rec.Credited = math.Add(rec.Credited, g)
}

// settleEnded credits a dormant position its payout and removes it from its
// ended cycle. When the last position has done so, the cycle's payout that no
// position was credited becomes reserved and the record is dropped.
func (a *levelAccount) settleEnded(u *position) {
	a.credit(u)
	rec := a.endedOf(u)
	rec.Open--
	if rec.Open == 0 {
		a.ReservedPayout = math.Add(a.ReservedPayout,
			math.SubOrZero(math.Mul(rec.Final.Earned, fineUnit()), rec.Credited))
		ended.Remove(cycleKey(a.Id, u.Cycle))
	}
	u.Amount = zero()
	u.Taken = zero()
}

// snapshot records amount as the position's deposit at the start of the open
// segment.
func (a *levelAccount) snapshot(u *position, amount *uint256.Uint) {
	u.Amount = amount
	u.Product = a.Live.Product.Clone()
	u.Sum = a.Live.sum(a.Live.Scale).Clone()
	u.Scale = a.Live.Scale
	u.Cycle = a.Cycle
	u.Taken = zero()
}

// settle folds the open segment, credits the position's gain and records the
// inventory it holds as its new deposit. A dormant position leaves its ended
// cycle with no inventory.
func (a *levelAccount) settle(u *position) {
	if a.dormant(u) {
		a.settleEnded(u)
	}
	changedScale := a.Live.Scale
	a.Live.fold(a.Inventory)
	emitBookCycleSnapshot(a.Id, a.Cycle, a.Live, changedScale)
	if a.current(u) {
		a.credit(u)
		left := a.remaining(u)
		if !left.IsZero() {
			a.snapshot(u, left)
			return
		}
		a.leave(u)
	}
	a.snapshot(u, zero())
}

// leave removes a credited position from the current cycle. Its fraction of a
// payout unit stays with it. When the last position leaves, the cycle closes.
func (a *levelAccount) leave(u *position) {
	u.Amount = zero()
	a.Providers--
	if a.Providers == 0 {
		a.close()
	}
}

// deposit adds amount units of inventory to the position.
func (a *levelAccount) deposit(u *position, amount *uint256.Uint) {
	a.settle(u)
	if u.Amount.IsZero() {
		a.Providers++
	}
	u.Amount = math.Add(u.Amount, math.Mul(amount, fineUnit()))
	a.Inventory = math.Add(a.Inventory, amount)
	a.Live.open(a.Inventory)
}

// withdraw takes amount whole units of inventory out of the position, or every
// whole unit for zero, and returns the units taken. Taking every whole unit
// removes the position from the cycle, and its fraction of a unit stays in the
// level. label names the inventory in the errors.
func (a *levelAccount) withdraw(u *position, amount *uint256.Uint, label string) *uint256.Uint {
	a.settle(u)
	whole := math.Min(math.Div(u.Amount, fineUnit()), a.Inventory)
	if whole.IsZero() {
		errors.Fail(errors.State, "no "+label+" to withdraw")
	}
	out := whole
	if !amount.IsZero() {
		out = amount.Clone()
	}
	if out.Gt(whole) {
		errors.Fail(errors.Transfer, "withdrawal exceeds the withdrawable "+label)
	}
	a.Inventory = math.Sub(a.Inventory, out)
	if out.Eq(whole) {
		a.leave(u)
	} else {
		u.Amount = math.Sub(u.Amount, math.Mul(out, fineUnit()))
	}
	if a.Providers == 0 {
		return out
	}
	// Positions whose part of the level rounds to nothing can remain when the
	// last whole unit leaves; they become dormant as after a fill.
	if a.Inventory.IsZero() {
		a.endCycle()
	} else {
		a.Live.open(a.Inventory)
	}
	return out
}

// claim credits the position's gain and pays its whole units of accrued
// payout. A dormant position also leaves its ended cycle.
func (a *levelAccount) claim(u *position) *uint256.Uint {
	if a.dormant(u) {
		a.settleEnded(u)
	} else {
		a.credit(u)
	}
	return a.pay(u)
}

// exit closes a position that holds no whole unit of inventory and pays its
// payout. label names the inventory in the errors.
func (a *levelAccount) exit(u *position, label string) *uint256.Uint {
	if !a.withdrawable(u).IsZero() {
		errors.Fail(errors.State, "position still holds "+label+" to withdraw")
	}
	if u.Amount.IsZero() && math.Div(u.Accrued, fineUnit()).IsZero() {
		errors.Fail(errors.State, "caller has no position")
	}
	if a.dormant(u) {
		a.settleEnded(u)
	} else if a.current(u) {
		a.credit(u)
		a.leave(u)
	}
	return a.pay(u)
}

// payable returns the whole units of an accrued payout, at most the payout the
// level holds unpaid.
func (a *levelAccount) payable(accrued *uint256.Uint) *uint256.Uint {
	return math.Min(math.Div(accrued, fineUnit()), math.Sub(a.Earned, a.Claimed))
}

// pay moves the payable whole units of the position's accrued payout out of
// the level.
func (a *levelAccount) pay(u *position) *uint256.Uint {
	out := a.payable(u.Accrued)
	if out.IsZero() {
		return out
	}
	u.Accrued = math.Sub(u.Accrued, math.Mul(out, fineUnit()))
	u.Paid = math.Add(u.Paid, out)
	a.Claimed = math.Add(a.Claimed, out)
	return out
}

// pending returns the whole units of payout a claim of the position would pay.
func (a *levelAccount) pending(u *position) *uint256.Uint {
	g, _ := a.newGain(u)
	return a.payable(math.Add(u.Accrued, g))
}

// levelUnits returns the liquidity units of the current cycle: the inventory
// at the start of the open segment, measured at the start of the cycle or of
// its last rescaling.
func (a *levelAccount) levelUnits() *uint256.Uint {
	return math.MulDiv(a.Live.SegmentDepth, startProduct(), a.Live.Product)
}

// positionUnits returns the liquidity units of a position of the current
// cycle: its deposit measured like levelUnits.
func (a *levelAccount) positionUnits(u *position) *uint256.Uint {
	gap := a.Live.Scale - u.Scale
	if !a.current(u) || gap > maxScaleGap {
		return zero()
	}
	units := math.MulDiv(u.Amount, startProduct(), math.Mul(u.Product, fineUnit()))
	return math.Div(units, scalePower(gap))
}
