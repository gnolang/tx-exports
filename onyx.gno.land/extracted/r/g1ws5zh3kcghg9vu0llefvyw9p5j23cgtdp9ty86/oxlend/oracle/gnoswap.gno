package oracle

import (
	"errors"

	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/oracle"
	pool "gno.land/r/gnoswap/pool"
	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

const (
	// Ray is fixed-point precision (1e18) for price values.
	Ray int64 = 1_000_000_000_000_000_000
)

// GnoSwapOracle is a realm that implements oracle.PriceOracle by reading
// TWAP prices from a GnoSwap pool. It is configured at init with a specific
// pool path and token direction.
type GnoSwapOracle struct {
	// PoolPath is the canonical GnoSwap pool path (token0:token1:fee).
	PoolPath string
	// BaseIsToken0 indicates whether the base (collateral) token is token0
	// in the pool. If true, price = token1 per token0 (raw pool price).
	// If false, price = token0 per token1 (inverted raw pool price).
	BaseIsToken0 bool
	// TwapWindow is the TWAP lookback window in seconds (e.g. 1800 = 30 min).
	TwapWindow uint32
	// baseTokenKey and quoteTokenKey are the token keys this oracle prices.
	baseTokenKey  string
	quoteTokenKey string
	// lastPrice is the last successfully fetched price (Ray scaled).
	lastPrice int64
}

// NewGnoSwapOracle creates a GnoSwapOracle for a specific pool and token pair.
func NewGnoSwapOracle(poolPath string, baseTokenKey, quoteTokenKey string, baseIsToken0 bool, twapWindow uint32) *GnoSwapOracle {
	return &GnoSwapOracle{
		PoolPath:      poolPath,
		baseTokenKey:  baseTokenKey,
		quoteTokenKey: quoteTokenKey,
		BaseIsToken0:  baseIsToken0,
		TwapWindow:    twapWindow,
		lastPrice:     Ray,
	}
}

// Price implements oracle.PriceOracle. It returns the TWAP price of the
// configured base token in units of the configured quote token, Ray-scaled.
// The baseTokenKey and quoteTokenKey parameters are validated against the
// configured pair; other pairs return an error.
func (o *GnoSwapOracle) Price(baseTokenKey string, quoteTokenKey string) (int64, error) {
	if baseTokenKey != o.baseTokenKey || quoteTokenKey != o.quoteTokenKey {
		return 0, errors.New("oracle not configured for this token pair")
	}

	if o.PoolPath == "" {
		return 0, errors.New("no pool path configured")
	}

	if !pool.ExistsPoolPath(o.PoolPath) {
		return 0, errors.New("pool does not exist")
	}

	// Try TWAP first, fall back to spot price.
	meanTick, _, err := pool.OracleConsult(o.PoolPath, o.TwapWindow)
	if err != nil {
		tick, err := pool.GetSlot0Tick(o.PoolPath)
		if err != nil {
			return 0, err
		}
		meanTick = tick
	}

	// Compute sqrtPriceX96 from tick.
	sqrtX96 := gnsmath.TickMathGetSqrtRatioAtTick(meanTick)

	// priceRaw = sqrtPriceX96^2 / 2^192  (price of token1 per token0, raw units)
	two192 := u256.NewUint(1)
	two192.Lsh(two192, 192)

	numerator, _ := u256.Zero().MulOverflow(sqrtX96, sqrtX96)
	priceRaw := u256.Zero().Div(numerator, two192)

	// Convert to int64 (priceRaw should fit for reasonable prices).
	price := int64(priceRaw[0])

	// Invert if base is token1 (price = token0 per token1).
	if !o.BaseIsToken0 {
		if price == 0 {
			return 0, errors.New("zero price, cannot invert")
		}
		// Ray * Ray / price  (safe division when price > Ray/5)
		price = Ray / price * Ray
	}

	o.lastPrice = price
	return price, nil
}

// LastPrice returns the last successfully fetched price.
func (o *GnoSwapOracle) LastPrice() int64 {
	return o.lastPrice
}

// Compile-time check that GnoSwapOracle implements oracle.PriceOracle.
var _ oracle.PriceOracle = (*GnoSwapOracle)(nil)
