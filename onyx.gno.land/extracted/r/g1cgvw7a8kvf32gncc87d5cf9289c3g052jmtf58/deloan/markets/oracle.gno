package markets

import (
	"errors"
	"strconv"
	"strings"

	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/tickprice"
	halt "gno.land/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/testnet/halt"
	"gno.land/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/testnet/pool"
)

// Oracle policy, fixed before launch as the spec requires:
//
//   - Prices come only from the GnoSwap pool TWAP over Window seconds. The
//     spot tick is never used as a price, because one swap can move it.
//   - Borrowing, and withdrawing collateral while a loan is open, also
//     require the spot tick to sit within MaxDeviation ticks of the TWAP.
//     When the market is moving fast the TWAP lags; refusing new risk until
//     they agree stops casual borrowing against a stale, too-high collateral
//     price. The comparison happens once, inside the caller's transaction,
//     so a borrower who moves the spot for that moment passes it (accepted;
//     docs/ORACLE.md, Known limits).
//   - Liquidation uses the TWAP alone, so a spot spike cannot be used to
//     liquidate healthy borrowers, and a volatile market can still be cleared.
//   - If the TWAP cannot be read (the pool lacks observation history for the
//     window, or the path is gone), everything that depends on price stops:
//     no borrows, no collateral withdrawals by borrowers, no liquidations.
//     Supply, withdraw of supplied assets, repay, adding collateral and
//     withdrawing collateral with no loan open keep working.
//   - A price that rounds to zero is invalid.
//   - While GnoSwap has halted its pools or its router, the price counts as
//     unavailable. A halted pool still answers Observe, but with a frozen
//     price nobody can trade at, and liquidators could not sell collateral.
//   - GnoSwap's pool is an upgradeable proxy whose admin (one key) can swap
//     the implementation instantly. The implementation path is pinned when a
//     market is created or its oracle is (re)approved; if it changes, the
//     price is unavailable until the owner re-approves it through the
//     timelock, giving users the delay to leave (third pass #1).
//   - The pool must keep at least one observation per second of the window.
//     GnoSwap writes an observation per block that moves the tick; with fewer
//     slots than blocks in a window, anyone swapping dust every block can
//     push the oldest observation inside the window and make the TWAP
//     unreadable, which stops liquidations. One per second covers any block
//     time, so that attack is impossible (internal review).
//     NOTE: this reads gno.land/r/gnoswap/halt/v1. If GnoSwap moves to a new
//     halt version, this check goes stale; the guardian can still pause.
//   - While the pool is locked (unlocked=false in slot0) nobody can swap, yet
//     Observe still answers with a frozen price. That counts as unavailable,
//     like a halt: liquidators could not sell, and the price is not a market.
//   - New risk also needs the pool's liquidity, averaged over the same window
//     as the price, to be at least MinLiquidity. The cost of moving the TWAP
//     scales with that liquidity, and the caps were sized against it; a
//     drained pool would make the price cheap to push. The average is the
//     harmonic mean from the pool's own seconds-per-liquidity accumulator, so
//     liquidity added for a block or two to pass the check barely counts.
//     Below the floor, borrows and collateral withdrawals stop; liquidations
//     continue on the TWAP so lenders stay protected. 0 turns the floor off
//     and is shown as such in every view.

const (
	MinWindow       uint32 = 600   // 10 minutes
	MaxWindow       uint32 = 43200 // 12 h; the observation floor (1/s) must fit GnoSwap's 65535
	MaxMaxDeviation int32  = 2000  // ~22% in price
)

var (
	errPoolTokens   = errors.New("markets: pool must pair exactly the loan and collateral tokens")
	errPoolMissing  = errors.New("markets: pool does not exist")
	errWindow       = errors.New("markets: TWAP window out of range")
	errDeviation    = errors.New("markets: max deviation out of range")
	errOracleDown   = errors.New("markets: oracle unavailable")
	errOracleMoving = errors.New("markets: spot price too far from TWAP; try again later")
	errDexHalted    = errors.New("markets: oracle unavailable: GnoSwap is halted")
	errCardinality  = errors.New("markets: oracle unavailable: pool keeps too few observations for the window")
	errPoolGone     = errors.New("markets: oracle unavailable: pool not found")
	errPoolUpgraded = errors.New("markets: oracle unavailable: GnoSwap pool implementation changed; awaiting owner re-approval")
	errPoolLocked   = errors.New("markets: oracle unavailable: GnoSwap pool is locked")
	errMinLiquidity = errors.New("markets: invalid minimum pool liquidity")
	errThinPool     = errors.New("markets: pool liquidity below the market's floor; borrowing paused until it recovers")
)

// CardinalityMargin is added to the window: at 1 s blocks a ring of exactly
// Window observations spans Window-1 seconds, one short (third pass U2).
const CardinalityMargin uint32 = 60

// OracleConfig prices a market from one GnoSwap pool.
type OracleConfig struct {
	Impl               string // pinned GnoSwap pool implementation path
	PoolPath           string // GnoSwap pool path "token0:token1:fee"
	CollateralIsToken0 bool
	Window             uint32     // TWAP seconds
	MaxDeviation       int32      // ticks allowed between spot and TWAP for new risk
	MinLiquidity       *u256.Uint // in-range pool liquidity required for new risk; 0 = off
}

func newOracleConfig(poolPath, loanToken, collateralToken string, window uint32, maxDeviation int32, minLiquidity string) OracleConfig {
	parts := strings.Split(poolPath, ":")
	if len(parts) != 3 {
		panic(errPoolTokens)
	}
	if _, err := strconv.ParseUint(parts[2], 10, 32); err != nil {
		panic(errPoolTokens)
	}
	t0, t1 := parts[0], parts[1]
	if !((t0 == collateralToken && t1 == loanToken) || (t0 == loanToken && t1 == collateralToken)) {
		panic(errPoolTokens)
	}
	if !pool.ExistsPoolPath(poolPath) {
		panic(errPoolMissing)
	}
	c := OracleConfig{PoolPath: poolPath, CollateralIsToken0: t0 == collateralToken,
		Impl: pool.GetImplementationPackagePath()}
	c.setTolerances(window, maxDeviation, minLiquidity)
	return c
}

func (c *OracleConfig) setTolerances(window uint32, maxDeviation int32, minLiquidity string) {
	if window < MinWindow || window > MaxWindow {
		panic(errWindow)
	}
	if maxDeviation < 1 || maxDeviation > MaxMaxDeviation {
		panic(errDeviation)
	}
	minLiq, err := u256.FromDecimal(minLiquidity)
	if err != nil {
		panic(errMinLiquidity)
	}
	c.Window, c.MaxDeviation, c.MinLiquidity = window, maxDeviation, minLiq
	c.Impl = pool.GetImplementationPackagePath() // (re)approval re-pins
}

// liveImpl is the GnoSwap pool implementation path in force right now.
func liveImpl() string { return pool.GetImplementationPackagePath() }

// Quote is one oracle reading.
type Quote struct {
	Price    *u256.Uint // loan units per collateral unit, 1e36-scaled; nil if Err
	TwapTick int32      // pool tick (token1 per token0), not direction-adjusted
	SpotTick int32
	// Liquidity is the pool's in-range liquidity (nil if unreadable). Thin
	// reports it below MinLiquidity; only new risk refuses a thin pool.
	Liquidity *u256.Uint
	Thin      bool
	Err       error
}

// Deviation is |spot - twap| in ticks.
func (q Quote) Deviation() int32 {
	d := q.SpotTick - q.TwapTick
	if d < 0 {
		return -d
	}
	return d
}

// read never panics on oracle failure; it reports it in Err so views can show
// the state and callers can decide.
func (c OracleConfig) read() Quote {
	if halt.IsHaltedPool() || halt.IsHaltedRouter() {
		return Quote{Err: errDexHalted}
	}
	// Existence first: the real proxy's GetSlot0 panics on an unknown path,
	// and read must never panic (third pass #2).
	if !pool.ExistsPoolPath(c.PoolPath) {
		return Quote{Err: errPoolGone}
	}
	if pool.GetImplementationPackagePath() != c.Impl {
		return Quote{Err: errPoolUpgraded}
	}
	if unlocked, err := pool.GetSlot0Unlocked(c.PoolPath); err != nil || !unlocked {
		return Quote{Err: errPoolLocked}
	}
	slot0 := pool.GetSlot0(c.PoolPath)
	if uint32(slot0.ObservationCardinality()) < c.Window+CardinalityMargin {
		return Quote{Err: errCardinality}
	}
	cums, spl, err := pool.Observe(c.PoolPath, []uint32{c.Window, 0})
	if err != nil || len(cums) != 2 || len(spl) != 2 {
		return Quote{Err: errOracleDown}
	}
	twap := tickprice.MeanTick(cums[0], cums[1], c.Window)
	spot, err := pool.GetSlot0Tick(c.PoolPath)
	if err != nil {
		return Quote{Err: errOracleDown}
	}
	t := twap
	if !c.CollateralIsToken0 {
		t = -t
	}
	p := tickprice.Price(t)
	if p.IsZero() {
		return Quote{Err: errOracleDown, TwapTick: twap, SpotTick: spot}
	}
	q := Quote{Price: p, TwapTick: twap, SpotTick: spot}
	q.Liquidity = meanLiquidity(spl[0], spl[1], c.Window)
	q.Thin = c.MinLiquidity != nil && !c.MinLiquidity.IsZero() &&
		(q.Liquidity == nil || q.Liquidity.Lt(c.MinLiquidity))
	return q
}

// meanLiquidity is the harmonic mean in-range liquidity over the window:
// window * 2^128 / (secondsPerLiquidityX128 now - then). nil when it cannot
// be read or no liquidity was in range at all; the caller treats nil as thin
// (fail closed for new risk).
func meanLiquidity(then, now string, window uint32) *u256.Uint {
	a, err1 := u256.FromDecimal(then)
	b, err2 := u256.FromDecimal(now)
	if err1 != nil || err2 != nil || !b.Gt(a) {
		return nil
	}
	d := new(u256.Uint).Sub(b, a)
	num := new(u256.Uint).Lsh(u256.NewUint(uint64(window)), 128)
	return new(u256.Uint).Div(num, d)
}

// priceForNewRisk is the price for borrows and collateral withdrawals.
func (c OracleConfig) priceForNewRisk() *u256.Uint {
	q := c.read()
	if q.Err != nil {
		panic(q.Err)
	}
	if q.Deviation() > c.MaxDeviation {
		panic(errOracleMoving)
	}
	if q.Thin {
		panic(errThinPool)
	}
	return q.Price
}

// priceForLiquidation is the TWAP price alone.
func (c OracleConfig) priceForLiquidation() *u256.Uint {
	q := c.read()
	if q.Err != nil {
		panic(q.Err)
	}
	return q.Price
}
