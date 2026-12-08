// Package market is the accounting engine of one isolated Deloan market.
//
// A market lends one loan token against one collateral token. It knows
// nothing about tokens, oracles or permissions: every method takes the
// current time and, where solvency matters, the oracle price as plain
// arguments, and returns the exact amounts the caller must move. The realm
// that owns a Market moves those tokens and enforces who may call what.
// Keeping the engine pure is what lets every solvency rule be tested here
// exhaustively.
//
// Accounting follows Morpho Blue: suppliers hold supply shares, borrowers
// hold debt shares, and fees grow the asset totals behind the shares, so
// accruing fees never touch individual positions. Risk controls follow
// Aave: a borrow limit (MaxLTV) below the liquidation threshold (LLTV),
// supply/borrow/collateral caps, and freeze/pause switches.
//
// Rounding always favours the market: shares minted and collateral seized
// round down, shares burned and debt owed round up.
package market

import (
	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/feerate"
	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/wmath"
	"gno.land/p/nt/avl/v0"
)

// PriceScale is the oracle price scale: a price is the number of loan-token
// base units one collateral base unit is worth, times 1e36. The wide scale
// keeps precision when the two tokens' base units differ by many decimals.
var PriceScale = u256.MustFromDecimal("1000000000000000000000000000000000000")

// FullLiquidationHF: below this health factor a position may be liquidated in
// full instead of up to CloseFactor (Aave V3 uses the same 0.95).
const FullLiquidationHF uint64 = 950_000_000_000_000_000

// MaxReserveFactor caps the protocol's share of fees at 50%.
const MaxReserveFactor uint64 = wmath.WAD / 2

// MaxLiquidationBonus caps the liquidation bonus at 50%. Besides being sane,
// it keeps 1 + bonus far from the uint64 limit (a bonus near 17.4 WAD would
// otherwise wrap and pass every other check).
const MaxLiquidationBonus uint64 = wmath.WAD / 2

// MinCloseFactor and MinLTVGap are floors under two parameters that a
// careless setting could make meaningless (fifth pass V29): a close factor of
// 1 wei lets a liquidation above FullLiquidationHF repay nothing worth the
// gas, and a MaxLTV a hair below LLTV lets the next tick liquidate a borrower
// who just borrowed at the limit.
const (
	MinCloseFactor uint64 = wmath.WAD / 10 // 10%
	MinLTVGap      uint64 = wmath.WAD / 50 // 2 percentage points
)

// Params is a market's risk configuration. WAD fields are 1e18 = 100%.
type Params struct {
	MaxLTV           uint64 // borrow and collateral-withdrawal limit
	LLTV             uint64 // liquidation threshold
	LiquidationBonus uint64 // extra collateral a liquidator receives, e.g. 0.05e18
	CloseFactor      uint64 // share of debt one liquidation may repay while HF >= FullLiquidationHF
	ReserveFactor    uint64 // share of fees credited to the fee recipient
	SupplyCap        int64  // max total supplied loan assets
	BorrowCap        int64  // max total borrowed loan assets
	CollateralCap    int64  // max total collateral
	// MinDebt is the smallest debt, in loan base units, that a borrow may
	// open or a partial repayment may leave (0 = none), so every loan is
	// worth a liquidator's gas (fifth pass V28). Repaying in full and
	// liquidations are never held to it.
	MinDebt int64
	Rate    feerate.Kinked
}

// Validate rejects parameter sets that are malformed or unsafe.
func (p Params) Validate() error {
	switch {
	case p.MaxLTV == 0 || p.MaxLTV >= p.LLTV:
		return ErrParamLTV
	case p.LLTV >= wmath.WAD:
		return ErrParamLTV
	case p.LLTV-p.MaxLTV < MinLTVGap:
		return ErrParamLTVGap
	case p.CloseFactor < MinCloseFactor || p.CloseFactor > wmath.WAD:
		return ErrParamCloseFactor
	case p.ReserveFactor > MaxReserveFactor:
		return ErrParamReserve
	case p.LiquidationBonus > MaxLiquidationBonus:
		return ErrParamBonus
	case p.SupplyCap < 0 || p.BorrowCap < 0 || p.CollateralCap < 0:
		return ErrParamCap
	case p.MinDebt < 0 || p.MinDebt > p.BorrowCap:
		return ErrParamMinDebt
	}
	// A liquidation must leave the borrower healthier, not sicker: the value
	// seized per unit repaid, LLTV * (1 + bonus), must stay below 1.
	seizedPerRepaid := wmath.WMulDown(wmath.U(p.LLTV), onePlus(p.LiquidationBonus))
	if !seizedPerRepaid.LtUint64(wmath.WAD) {
		return ErrParamBonus
	}
	return p.Rate.Validate()
}

// Position is one account's stake in a market.
type Position struct {
	SupplyShares *u256.Uint
	BorrowShares *u256.Uint
	Collateral   *u256.Uint
}

func newPosition() *Position {
	return &Position{SupplyShares: u256.Zero(), BorrowShares: u256.Zero(), Collateral: u256.Zero()}
}

// IsEmpty reports whether the position holds nothing.
func (p *Position) IsEmpty() bool {
	return p.SupplyShares.IsZero() && p.BorrowShares.IsZero() && p.Collateral.IsZero()
}

// Market is one isolated lending market.
type Market struct {
	Params       Params
	FeeRecipient address

	TotalSupplyAssets *u256.Uint
	TotalSupplyShares *u256.Uint
	TotalBorrowAssets *u256.Uint
	TotalBorrowShares *u256.Uint
	TotalCollateral   *u256.Uint
	LastUpdate        int64 // unix seconds of the last accrual

	// FeeRemainder carries the fraction of a base unit of fees that
	// rounding would otherwise drop, scaled by WAD. Without it, accruing
	// every few seconds on a small 6-decimal market books zero fees
	// forever (review F1); with it, accrual frequency does not matter.
	FeeRemainder *u256.Uint

	// ReserveRemainder does the same for the reserve's share of fees: the
	// reserve is floored to whole units on every accrual, and without the
	// carry, accruing often erased it while borrowers still paid the full
	// fee (fifth pass V8, fourth pass A1).
	ReserveRemainder *u256.Uint

	// Frozen stops new exposure (supply, borrow, collateral deposits except
	// by existing borrowers) while every exit and liquidation keeps working. Paused additionally stops
	// withdrawals and liquidations; repaying and adding collateral stay open
	// because they can only make the market safer.
	Frozen bool
	Paused bool

	positions *avl.Tree // address string -> *Position
}

// New creates an empty market. now is the creation time.
func New(p Params, feeRecipient address, now int64) *Market {
	if err := p.Validate(); err != nil {
		panic(err)
	}
	if !feeRecipient.IsValid() {
		panic(ErrBadAddress)
	}
	return &Market{
		Params:            p,
		FeeRecipient:      feeRecipient,
		TotalSupplyAssets: u256.Zero(),
		TotalSupplyShares: u256.Zero(),
		TotalBorrowAssets: u256.Zero(),
		TotalBorrowShares: u256.Zero(),
		TotalCollateral:   u256.Zero(),
		LastUpdate:        now,
		FeeRemainder:      u256.Zero(),
		ReserveRemainder:  u256.Zero(),
		positions:         avl.NewTree(),
	}
}

// Position returns a copy of addr's position (zero if none).
func (m *Market) Position(addr address) Position {
	p := m.pos(addr, false)
	if p == nil {
		return *newPosition()
	}
	return Position{
		SupplyShares: p.SupplyShares.Clone(),
		BorrowShares: p.BorrowShares.Clone(),
		Collateral:   p.Collateral.Clone(),
	}
}

// IteratePositions calls cb for every open position until cb returns true.
func (m *Market) IteratePositions(cb func(addr address, p Position) bool) {
	m.positions.Iterate("", "", func(k string, v any) bool {
		p := v.(*Position)
		return cb(address(k), Position{p.SupplyShares.Clone(), p.BorrowShares.Clone(), p.Collateral.Clone()})
	})
}

// IteratePositionsAfter is IteratePositions starting strictly after the
// address `after` ("" starts at the beginning), so callers can page through
// positions in O(log n + page) instead of skipping from the start each time.
func (m *Market) IteratePositionsAfter(after string, cb func(addr address, p Position) bool) {
	m.positions.Iterate(after, "", func(k string, v any) bool {
		if k == after {
			return false
		}
		p := v.(*Position)
		return cb(address(k), Position{p.SupplyShares.Clone(), p.BorrowShares.Clone(), p.Collateral.Clone()})
	})
}

// PositionCount returns the number of open positions.
func (m *Market) PositionCount() int { return m.positions.Size() }

func (m *Market) pos(addr address, create bool) *Position {
	if v := m.positions.Get(addr.String()); v != nil {
		return v.(*Position)
	}
	if !create {
		return nil
	}
	if !addr.IsValid() {
		panic(ErrBadAddress)
	}
	p := newPosition()
	m.positions.Set(addr.String(), p)
	return p
}

// prune drops a position that no longer holds anything, so storage does not
// grow with every account that ever touched the market.
func (m *Market) prune(addr address, p *Position) {
	if p.IsEmpty() {
		m.positions.Remove(addr.String())
	}
}

// ---- fees ----

// Accrue brings fees up to now. Every state-changing method calls it
// first; the realm must also call it before changing Params, so the old
// rates apply to the time they were in force.
func (m *Market) Accrue(now int64) {
	if now <= m.LastUpdate {
		return
	}
	dt := uint64(now - m.LastUpdate)
	m.LastUpdate = now
	if m.TotalBorrowAssets.IsZero() {
		return
	}
	fees, rem := m.feesFor(dt)
	m.FeeRemainder = rem
	if fees.IsZero() {
		return
	}
	m.TotalBorrowAssets = wmath.Add(m.TotalBorrowAssets, fees)
	m.TotalSupplyAssets = wmath.Add(m.TotalSupplyAssets, fees)

	if m.Params.ReserveFactor == 0 {
		return
	}
	// The reserve is paid as newly minted supply shares, priced as if the reserve
	// had not yet been added, so existing suppliers are diluted by exactly
	// the reserve and nothing more. Its fraction of a unit is carried in
	// ReserveRemainder, so accrual frequency does not change it.
	reserve, rem := m.reserveFor(fees)
	m.ReserveRemainder = rem
	if reserve.IsZero() {
		return
	}
	reserveShares := wmath.ToSharesDown(reserve, wmath.Sub(m.TotalSupplyAssets, reserve), m.TotalSupplyShares)
	if reserveShares.IsZero() {
		// Only if one share were worth more than the reserve, far beyond any
		// real market; keep the reserve for a later accrual, not drop it.
		m.ReserveRemainder = wmath.Add(rem, wmath.MulDivDown(reserve, wmath.Wad(), wmath.U(1)))
		return
	}
	p := m.pos(m.FeeRecipient, true)
	p.SupplyShares = wmath.Add(p.SupplyShares, reserveShares)
	m.TotalSupplyShares = wmath.Add(m.TotalSupplyShares, reserveShares)
}

// reserveFor returns the whole units of fees due to the reserve, plus the new
// WAD-scaled remainder to carry forward.
func (m *Market) reserveFor(fees *u256.Uint) (*u256.Uint, *u256.Uint) {
	scaled := wmath.Add(wmath.MulDivDown(fees, wmath.U(m.Params.ReserveFactor), wmath.U(1)), m.reserveRemainder())
	return new(u256.Uint).Div(scaled, wmath.Wad()), new(u256.Uint).Mod(scaled, wmath.Wad())
}

// reserveRemainder tolerates markets created before the field existed.
func (m *Market) reserveRemainder() *u256.Uint {
	if m.ReserveRemainder == nil {
		return u256.Zero()
	}
	return m.ReserveRemainder
}

// feesFor returns the whole units of fees owed for dt seconds at the
// current rate, plus the new WAD-scaled remainder to carry forward.
func (m *Market) feesFor(dt uint64) (*u256.Uint, *u256.Uint) {
	rate := m.Params.Rate.BorrowRate(m.TotalSupplyAssets, m.TotalBorrowAssets)
	scaled := wmath.Add(wmath.MulDivDown(m.TotalBorrowAssets, wmath.WTaylorCompounded(rate, dt), wmath.U(1)),
		m.remainder())
	return new(u256.Uint).Div(scaled, wmath.Wad()), new(u256.Uint).Mod(scaled, wmath.Wad())
}

// remainder tolerates markets created before the field existed.
func (m *Market) remainder() *u256.Uint {
	if m.FeeRemainder == nil {
		return u256.Zero()
	}
	return m.FeeRemainder
}

// ---- supply side ----

// Supply credits assets to onBehalf. Returns the shares minted. The caller
// must pull `assets` of the loan token into the market.
func (m *Market) Supply(now int64, onBehalf address, assets int64) *u256.Uint {
	m.mustOpen()
	a := positive(assets)
	m.Accrue(now)
	shares := wmath.ToSharesDown(a, m.TotalSupplyAssets, m.TotalSupplyShares)
	if shares.IsZero() {
		panic(ErrZeroShares)
	}
	newTotal := wmath.Add(m.TotalSupplyAssets, a)
	if newTotal.GtUint64(uint64(m.Params.SupplyCap)) {
		panic(ErrSupplyCap)
	}
	p := m.pos(onBehalf, true)
	m.TotalSupplyAssets = newTotal
	m.TotalSupplyShares = wmath.Add(m.TotalSupplyShares, shares)
	p.SupplyShares = wmath.Add(p.SupplyShares, shares)
	return shares
}

// Withdraw redeems up to `assets` of owner's supply. Asking for at least the
// full balance withdraws everything. Returns the assets the caller must send
// out of the market (0 when a worthless position is closed).
func (m *Market) Withdraw(now int64, owner address, assets int64) int64 {
	m.mustNotPaused()
	a := positive(assets)
	m.Accrue(now)
	p := m.pos(owner, false)
	if p == nil || p.SupplyShares.IsZero() {
		panic(ErrNoPosition)
	}
	var shares *u256.Uint
	all := wmath.ToAssetsDown(p.SupplyShares, m.TotalSupplyAssets, m.TotalSupplyShares)
	if all.IsZero() {
		// The shares are worth less than one unit (possible after a bad-debt
		// event diluted them). Burn them and close the position so it does not
		// linger in the tree forever; nothing is paid out (third pass #7).
		m.TotalSupplyShares = wmath.Sub(m.TotalSupplyShares, p.SupplyShares)
		p.SupplyShares = u256.Zero()
		m.prune(owner, p)
		return 0
	}
	if a.Gte(all) {
		shares, a = p.SupplyShares.Clone(), all
	} else {
		shares = wmath.ToSharesUp(a, m.TotalSupplyAssets, m.TotalSupplyShares)
	}
	if a.IsZero() {
		panic(ErrZeroAssets)
	}
	available := wmath.Sub(m.TotalSupplyAssets, m.TotalBorrowAssets)
	if a.Gt(available) {
		panic(ErrLiquidity)
	}
	p.SupplyShares = wmath.Sub(p.SupplyShares, shares)
	m.TotalSupplyShares = wmath.Sub(m.TotalSupplyShares, shares)
	m.TotalSupplyAssets = wmath.Sub(m.TotalSupplyAssets, a)
	m.prune(owner, p)
	return toInt64(a)
}

// ---- collateral ----

// SupplyCollateral credits collateral to onBehalf. The caller must pull
// `amount` of the collateral token into the market.
func (m *Market) SupplyCollateral(onBehalf address, amount int64) {
	// Frozen stops new exposure, but a borrower may always add collateral to
	// defend an existing loan, since liquidations continue while frozen;
	// allowed while paused for the same reason. A borrower may also go past
	// the collateral cap, which an idle deposit could otherwise fill just
	// before a fall (fifth pass V11). Borrow refuses while the total is over
	// the cap, so the cap still bounds what can be borrowed.
	p := m.pos(onBehalf, false)
	defending := p != nil && !p.BorrowShares.IsZero()
	if m.Frozen && !defending {
		panic(ErrFrozen)
	}
	a := positive(amount)
	newTotal := wmath.Add(m.TotalCollateral, a)
	if !defending && newTotal.GtUint64(uint64(m.Params.CollateralCap)) {
		panic(ErrCollateralCap)
	}
	if p == nil {
		p = m.pos(onBehalf, true)
	}
	m.TotalCollateral = newTotal
	p.Collateral = wmath.Add(p.Collateral, a)
}

// WithdrawCollateral releases collateral to owner if the position stays
// within MaxLTV at price. Returns the amount the caller must send out.
func (m *Market) WithdrawCollateral(now int64, owner address, amount int64, price *u256.Uint) int64 {
	m.mustNotPaused()
	a := positive(amount)
	m.Accrue(now)
	p := m.pos(owner, false)
	if p == nil || p.Collateral.Lt(a) {
		panic(ErrInsufficientCollateral)
	}
	after := Position{SupplyShares: p.SupplyShares, BorrowShares: p.BorrowShares, Collateral: wmath.Sub(p.Collateral, a)}
	if !m.debtWithin(&after, price, m.Params.MaxLTV, m.TotalBorrowAssets, m.TotalBorrowShares) {
		panic(ErrUnhealthy)
	}
	p.Collateral = after.Collateral
	m.TotalCollateral = wmath.Sub(m.TotalCollateral, a)
	m.prune(owner, p)
	return toInt64(a)
}

// ---- borrow side ----

// Borrow lends `assets` to borrower if the position stays within MaxLTV at
// price. Returns the debt shares minted. The caller must send `assets` out.
func (m *Market) Borrow(now int64, borrower address, assets int64, price *u256.Uint) *u256.Uint {
	m.mustOpen()
	a := positive(assets)
	m.Accrue(now)
	p := m.pos(borrower, false)
	if p == nil || p.Collateral.IsZero() {
		panic(ErrUnhealthy)
	}
	// Defensive top-ups may take the collateral total past its cap; no new
	// debt until it is back under (fifth pass V11).
	if m.TotalCollateral.GtUint64(uint64(m.Params.CollateralCap)) {
		panic(ErrCollateralCap)
	}
	shares := wmath.ToSharesUp(a, m.TotalBorrowAssets, m.TotalBorrowShares)
	newAssets := wmath.Add(m.TotalBorrowAssets, a)
	newShares := wmath.Add(m.TotalBorrowShares, shares)
	if newAssets.GtUint64(uint64(m.Params.BorrowCap)) {
		panic(ErrBorrowCap)
	}
	if newAssets.Gt(m.TotalSupplyAssets) {
		panic(ErrLiquidity)
	}
	after := Position{SupplyShares: p.SupplyShares, BorrowShares: wmath.Add(p.BorrowShares, shares), Collateral: p.Collateral}
	if wmath.ToAssetsUp(after.BorrowShares, newAssets, newShares).LtUint64(uint64(m.Params.MinDebt)) {
		panic(ErrMinDebt)
	}
	if !m.debtWithin(&after, price, m.Params.MaxLTV, newAssets, newShares) {
		panic(ErrUnhealthy)
	}
	m.TotalBorrowAssets, m.TotalBorrowShares = newAssets, newShares
	p.BorrowShares = after.BorrowShares
	return shares
}

// Repay reduces onBehalf's debt by up to `assets`. Offering at least the full
// debt repays it in full. Returns the assets the caller must pull in, which is
// never more than offered.
func (m *Market) Repay(now int64, onBehalf address, assets int64) int64 {
	// Allowed while frozen or paused: repaying only reduces risk.
	a := positive(assets)
	m.Accrue(now)
	p := m.pos(onBehalf, false)
	if p == nil || p.BorrowShares.IsZero() {
		panic(ErrNoPosition)
	}
	var shares *u256.Uint
	if debt := wmath.ToAssetsUp(p.BorrowShares, m.TotalBorrowAssets, m.TotalBorrowShares); a.Gte(debt) {
		shares, a = p.BorrowShares.Clone(), debt
	} else {
		shares = wmath.ToSharesDown(a, m.TotalBorrowAssets, m.TotalBorrowShares)
		if shares.IsZero() {
			panic(ErrZeroShares)
		}
		// A partial repayment may not leave a loan too small to be worth
		// liquidating (fifth pass V28). Repaying in full is always allowed.
		left := wmath.ToAssetsUp(wmath.Sub(p.BorrowShares, shares), m.TotalBorrowAssets, m.TotalBorrowShares)
		if left.LtUint64(uint64(m.Params.MinDebt)) {
			panic(ErrMinDebt)
		}
	}
	m.burnDebt(p, shares, a)
	m.settle()
	m.prune(onBehalf, p)
	return toInt64(a)
}

// burnDebt takes shares off p's debt. TotalBorrowAssets drops by the value
// of the shares rounded DOWN, never more, so rounding can only raise what
// each remaining share is worth. Taking out the rounded-up amount, as before,
// let a market's only borrower repeat tiny borrows and full repayments until
// shares per asset grew so large that every later position overflowed and
// could never be repaid, withdrawn or liquidated (fifth pass V1). paid is
// what the payer hands in for the shares; whatever it exceeds their value by
// is credited to suppliers. Returns the value taken out.
func (m *Market) burnDebt(p *Position, shares, paid *u256.Uint) *u256.Uint {
	value := wmath.ToAssetsDown(shares, m.TotalBorrowAssets, m.TotalBorrowShares)
	p.BorrowShares = wmath.Sub(p.BorrowShares, shares)
	m.TotalBorrowShares = wmath.Sub(m.TotalBorrowShares, shares)
	m.TotalBorrowAssets = wmath.Sub(m.TotalBorrowAssets, value)
	if paid.Gt(value) {
		m.TotalSupplyAssets = wmath.Add(m.TotalSupplyAssets, wmath.Sub(paid, value))
	}
	return value
}

// writeOff cancels shares of p's debt that will never be paid. Their value,
// rounded down as in burnDebt, comes off both totals: suppliers bear the
// loss. Returns the amount written off.
func (m *Market) writeOff(p *Position, shares *u256.Uint) *u256.Uint {
	value := m.burnDebt(p, shares, u256.Zero())
	m.TotalSupplyAssets = zeroFloorSub(m.TotalSupplyAssets, value)
	return value
}

// settle clears the borrow side once no debt shares remain. Burns round
// down, so a few units can stay in TotalBorrowAssets that nobody owes (they
// sit behind the virtual shares); left there they would earn phantom fees
// and hold back liquidity. They come off both totals, so the cash suppliers
// can withdraw does not change. Returns the amount cleared.
func (m *Market) settle() *u256.Uint {
	if !m.TotalBorrowShares.IsZero() || m.TotalBorrowAssets.IsZero() {
		return u256.Zero()
	}
	left := m.TotalBorrowAssets
	m.TotalBorrowAssets = u256.Zero()
	m.TotalSupplyAssets = zeroFloorSub(m.TotalSupplyAssets, left)
	return left
}

// ---- liquidation ----

// LiquidationResult is what a liquidation moved.
type LiquidationResult struct {
	Repaid  int64 // loan assets the liquidator must pull in
	Seized  int64 // collateral the liquidator receives
	BadDebt int64 // debt written off against suppliers
}

// Liquidate lets anyone repay up to `assets` of an unhealthy borrower's debt
// and receive collateral worth the repayment plus LiquidationBonus. Repaid is
// never more than `assets`. Whatever debt the collateral left behind cannot
// cover, net of the bonus, is bad: it is written off against suppliers in the
// same call, so the market's books stay truthful.
func (m *Market) Liquidate(now int64, borrower address, assets int64, price *u256.Uint) LiquidationResult {
	m.mustNotPaused()
	a := positive(assets)
	mustPrice(price)
	m.Accrue(now)
	p := m.pos(borrower, false)
	if p == nil || p.BorrowShares.IsZero() {
		panic(ErrNoPosition)
	}
	if m.withinLimit(p, price, m.Params.LLTV) {
		panic(ErrHealthy)
	}

	debt := wmath.ToAssetsUp(p.BorrowShares, m.TotalBorrowAssets, m.TotalBorrowShares)
	maxRepay := debt
	if hf := m.healthFactor(p, price); hf.GtUint64(FullLiquidationHF - 1) {
		maxRepay = wmath.WMulUp(debt, wmath.U(m.Params.CloseFactor))
	}
	offered := a
	a = wmath.Min(a, maxRepay)

	bonus := onePlus(m.Params.LiquidationBonus)
	shares := wmath.Min(wmath.ToSharesDown(a, m.TotalBorrowAssets, m.TotalBorrowShares), p.BorrowShares)
	repaid := wmath.ToAssetsUp(shares, m.TotalBorrowAssets, m.TotalBorrowShares)
	seized := wmath.MulDivDown(wmath.WMulDown(repaid, bonus), PriceScale, price)

	exhausted := seized.Gt(p.Collateral)
	// Coarse collateral: one unit can be worth more than the repayment
	// allowed, so the seize rounds to zero. Sell one whole unit rather than
	// leave the position unliquidatable (review E3; third pass extended it
	// to the close-factor band). The close factor is then exceeded by less
	// than one collateral unit, the smallest possible step.
	indivisible := seized.IsZero() && !p.Collateral.IsZero()
	if exhausted || indivisible {
		// Take the collateral (all of it, or one unit) and charge the
		// liquidator what it is worth net of the bonus, capped at the debt.
		if exhausted {
			seized = p.Collateral.Clone()
		} else {
			seized = wmath.U(1)
		}
		need := wmath.WDivUp(wmath.MulDivUp(seized, price, PriceScale), bonus)
		shares = wmath.Min(wmath.ToSharesUp(need, m.TotalBorrowAssets, m.TotalBorrowShares), p.BorrowShares)
		repaid = wmath.ToAssetsUp(shares, m.TotalBorrowAssets, m.TotalBorrowShares)
		// Cap at what may be charged: the close-factor amount when collateral
		// runs out, the full offer for one indivisible unit (it may exceed the
		// close factor by less than one unit, but never the offer).
		limit := a
		if indivisible {
			limit = offered
		}
		if repaid.Gt(limit) {
			// Never charge more than offered (review F4). Scale the seize down
			// to what the offer buys; if that is nothing, refuse.
			shares = wmath.Min(wmath.ToSharesDown(limit, m.TotalBorrowAssets, m.TotalBorrowShares), shares)
			repaid = wmath.ToAssetsUp(shares, m.TotalBorrowAssets, m.TotalBorrowShares)
			seized = wmath.Min(wmath.MulDivDown(wmath.WMulDown(repaid, bonus), PriceScale, price), seized)
		}
	}
	if shares.IsZero() || seized.IsZero() {
		panic(ErrZeroShares)
	}

	m.burnDebt(p, shares, repaid)
	p.Collateral = wmath.Sub(p.Collateral, seized)
	m.TotalCollateral = wmath.Sub(m.TotalCollateral, seized)

	res := LiquidationResult{Repaid: toInt64(repaid), Seized: toInt64(seized)}
	// Debt that the remaining collateral can no longer cover, even sold whole
	// at the liquidation discount, is bad debt now and is written off at once.
	// Waiting for the last unit of collateral let a liquidator who also
	// supplies leave dust, withdraw at par and move the loss onto the other
	// suppliers (fifth pass V7). Liquidating at the bonus leaves this
	// shortfall unchanged, so it is exactly the loss a full liquidation at
	// this price would realise. With no collateral left, all of it is bad.
	bad := u256.Zero()
	if !p.BorrowShares.IsZero() {
		debt := wmath.ToAssetsUp(p.BorrowShares, m.TotalBorrowAssets, m.TotalBorrowShares)
		cover := wmath.WDivDown(m.collateralValue(p, price), bonus)
		if debt.Gt(cover) {
			burn := p.BorrowShares.Clone()
			if !cover.IsZero() {
				burn = wmath.Min(wmath.ToSharesUp(wmath.Sub(debt, cover), m.TotalBorrowAssets, m.TotalBorrowShares), burn)
			}
			bad = m.writeOff(p, burn)
		}
	}
	res.BadDebt = toInt64(wmath.Add(bad, m.settle()))
	m.prune(borrower, p)
	return res
}

// ---- views ----

// accruedBorrow returns the borrow total as Accrue(now) would leave it,
// without writing anything. Views use it so a debt that grew since the last
// transaction is not understated.
func (m *Market) accruedBorrow(now int64) *u256.Uint {
	if now <= m.LastUpdate || m.TotalBorrowAssets.IsZero() {
		return m.TotalBorrowAssets
	}
	fees, _ := m.feesFor(uint64(now - m.LastUpdate))
	return wmath.Add(m.TotalBorrowAssets, fees)
}

// TotalsAt returns total supplied and borrowed assets as Accrue(now) would
// leave them, without writing. Fees add to both.
func (m *Market) TotalsAt(now int64) (supplied, borrowed *u256.Uint) {
	b := m.accruedBorrow(now)
	fees := wmath.Sub(b, m.TotalBorrowAssets)
	return wmath.Add(m.TotalSupplyAssets, fees), b
}

// SupplyBalanceAt returns what owner could withdraw at time now, ignoring
// liquidity. It counts the reserve shares accrual would mint, so it matches what
// Withdraw would pay after an Accrue(now).
func (m *Market) SupplyBalanceAt(now int64, owner address) *u256.Uint {
	own := u256.Zero()
	if p := m.pos(owner, false); p != nil {
		own = p.SupplyShares
	}
	supplied, _ := m.TotalsAt(now)
	shares := m.TotalSupplyShares
	if fees := wmath.Sub(supplied, m.TotalSupplyAssets); !fees.IsZero() && m.Params.ReserveFactor > 0 {
		reserve, _ := m.reserveFor(fees)
		reserveShares := wmath.ToSharesDown(reserve, wmath.Sub(supplied, reserve), m.TotalSupplyShares)
		shares = wmath.Add(shares, reserveShares)
		if owner == m.FeeRecipient {
			own = wmath.Add(own, reserveShares)
		}
	}
	if own.IsZero() {
		return u256.Zero()
	}
	return wmath.ToAssetsDown(own, supplied, shares)
}

// DebtAt returns what borrower owes at time now, including fees not yet
// accrued on chain.
func (m *Market) DebtAt(now int64, borrower address) *u256.Uint {
	p := m.pos(borrower, false)
	if p == nil {
		return u256.Zero()
	}
	return wmath.ToAssetsUp(p.BorrowShares, m.accruedBorrow(now), m.TotalBorrowShares)
}

// HealthFactorAt is HealthFactor including fees up to now.
func (m *Market) HealthFactorAt(now int64, borrower address, price *u256.Uint) *u256.Uint {
	p := m.pos(borrower, false)
	if p == nil || p.BorrowShares.IsZero() {
		return maxUint()
	}
	mustPrice(price)
	debt := wmath.ToAssetsUp(p.BorrowShares, m.accruedBorrow(now), m.TotalBorrowShares)
	return wmath.WDivDown(wmath.WMulDown(m.collateralValue(p, price), wmath.U(m.Params.LLTV)), debt)
}

// IsLiquidatableAt reports whether Liquidate at time now and price would
// accept this borrower. Liquidation bots should use this, not IsLiquidatable.
func (m *Market) IsLiquidatableAt(now int64, borrower address, price *u256.Uint) bool {
	p := m.pos(borrower, false)
	return p != nil && !p.BorrowShares.IsZero() &&
		!m.debtWithin(p, price, m.Params.LLTV, m.accruedBorrow(now), m.TotalBorrowShares)
}

// SupplyBalance returns what owner could withdraw ignoring liquidity, as of
// the last accrual.
func (m *Market) SupplyBalance(owner address) *u256.Uint {
	p := m.pos(owner, false)
	if p == nil {
		return u256.Zero()
	}
	return wmath.ToAssetsDown(p.SupplyShares, m.TotalSupplyAssets, m.TotalSupplyShares)
}

// Debt returns what borrower owes as of the last accrual.
func (m *Market) Debt(borrower address) *u256.Uint {
	p := m.pos(borrower, false)
	if p == nil {
		return u256.Zero()
	}
	return wmath.ToAssetsUp(p.BorrowShares, m.TotalBorrowAssets, m.TotalBorrowShares)
}

// HealthFactor returns collateralValue * LLTV / debt as WAD; below 1.0 the
// position can be liquidated. A position with no debt reports the maximum.
func (m *Market) HealthFactor(borrower address, price *u256.Uint) *u256.Uint {
	p := m.pos(borrower, false)
	if p == nil {
		return maxUint()
	}
	return m.healthFactor(p, price)
}

// IsLiquidatable reports whether borrower can be liquidated at price.
func (m *Market) IsLiquidatable(borrower address, price *u256.Uint) bool {
	p := m.pos(borrower, false)
	return p != nil && !p.BorrowShares.IsZero() && !m.withinLimit(p, price, m.Params.LLTV)
}

// AvailableLiquidity returns loan assets that can be borrowed or withdrawn.
func (m *Market) AvailableLiquidity() *u256.Uint {
	return zeroFloorSub(m.TotalSupplyAssets, m.TotalBorrowAssets)
}

// ---- internals ----

func (m *Market) collateralValue(p *Position, price *u256.Uint) *u256.Uint {
	return wmath.MulDivDown(p.Collateral, price, PriceScale)
}

// withinLimit reports whether debt <= collateralValue * limit.
func (m *Market) withinLimit(p *Position, price *u256.Uint, limit uint64) bool {
	return m.debtWithin(p, price, limit, m.TotalBorrowAssets, m.TotalBorrowShares)
}

// debtWithin is withinLimit against explicit borrow totals, so a method can
// test a prospective state before writing any of it.
func (m *Market) debtWithin(p *Position, price *u256.Uint, limit uint64, totalAssets, totalShares *u256.Uint) bool {
	if p.BorrowShares.IsZero() {
		return true
	}
	mustPrice(price)
	debt := wmath.ToAssetsUp(p.BorrowShares, totalAssets, totalShares)
	return debt.Lte(wmath.WMulDown(m.collateralValue(p, price), wmath.U(limit)))
}

func (m *Market) healthFactor(p *Position, price *u256.Uint) *u256.Uint {
	if p.BorrowShares.IsZero() {
		return maxUint()
	}
	mustPrice(price)
	debt := wmath.ToAssetsUp(p.BorrowShares, m.TotalBorrowAssets, m.TotalBorrowShares)
	return wmath.WDivDown(wmath.WMulDown(m.collateralValue(p, price), wmath.U(m.Params.LLTV)), debt)
}

func (m *Market) mustOpen() {
	if m.Paused {
		panic(ErrPaused)
	}
	if m.Frozen {
		panic(ErrFrozen)
	}
}

func (m *Market) mustNotPaused() {
	if m.Paused {
		panic(ErrPaused)
	}
}

func mustPrice(price *u256.Uint) {
	if price == nil || price.IsZero() {
		panic(ErrBadPrice)
	}
}

func positive(v int64) *u256.Uint {
	if v <= 0 {
		panic(ErrZeroAssets)
	}
	return wmath.U(uint64(v))
}

func toInt64(v *u256.Uint) int64 {
	if !v.IsUint64() || v.Uint64() > 1<<63-1 {
		panic(ErrOverflow)
	}
	return int64(v.Uint64())
}

func zeroFloorSub(x, y *u256.Uint) *u256.Uint {
	if y.Gte(x) {
		return u256.Zero()
	}
	return wmath.Sub(x, y)
}

func maxUint() *u256.Uint { return new(u256.Uint).SetAllOne() }

// onePlus returns WAD + x in 256 bits, never wrapping.
func onePlus(x uint64) *u256.Uint { return wmath.Add(wmath.Wad(), wmath.U(x)) }
