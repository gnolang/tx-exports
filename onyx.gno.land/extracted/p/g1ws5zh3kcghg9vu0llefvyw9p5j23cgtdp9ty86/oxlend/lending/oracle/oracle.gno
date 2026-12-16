package oracle

import "errors"

const (
	// Ray is fixed-point precision for price values (1e18).
	Ray int64 = 1_000_000_000_000_000_000

	// BPDenom is the basis points denominator (10000 = 100%).
	BPDenom int64 = 10_000
)

// PriceOracle is the interface for price feeds used by the lending protocol.
// Price returns the price of one unit of baseToken in units of quoteToken,
// scaled by Ray (1e18). E.g. price of GNOT in GNS at 1:1 returns Ray.
//
// Pure packages can implement this interface and be reused across realms.
// Realm implementations (e.g. GnoSwap TWAP adapter) live in /r/ packages
// that can import pool realms like gno.land/r/gnoswap/pool.
type PriceOracle interface {
	Price(baseTokenKey string, quoteTokenKey string) (price int64, err error)
}

// FixedPriceOracle returns a constant price for testing and development.
type FixedPriceOracle struct {
	fixedPrice int64
}

// NewFixedPriceOracle creates a FixedPriceOracle with the given Ray-scaled price.
func NewFixedPriceOracle(price int64) *FixedPriceOracle {
	return &FixedPriceOracle{fixedPrice: price}
}

// Price returns the fixed price.
func (o *FixedPriceOracle) Price(baseTokenKey string, quoteTokenKey string) (int64, error) {
	if o.fixedPrice <= 0 {
		return 0, errors.New("fixed price not set")
	}
	return o.fixedPrice, nil
}

// TokenPriceRegistry wraps a PriceOracle and caches prices per token pair.
type TokenPriceRegistry struct {
	oracle PriceOracle
	// cache maps "base:quote" -> price
	cache map[string]int64
}

// NewTokenPriceRegistry creates a price registry backed by the given oracle.
func NewTokenPriceRegistry(oracle PriceOracle) *TokenPriceRegistry {
	return &TokenPriceRegistry{
		oracle: oracle,
		cache:  make(map[string]int64),
	}
}

// Price returns the cached or freshly fetched price for a token pair.
func (r *TokenPriceRegistry) Price(baseTokenKey string, quoteTokenKey string) (int64, error) {
	key := baseTokenKey + ":" + quoteTokenKey
	if price, ok := r.cache[key]; ok {
		return price, nil
	}
	price, err := r.oracle.Price(baseTokenKey, quoteTokenKey)
	if err != nil {
		return 0, err
	}
	r.cache[key] = price
	return price, nil
}
