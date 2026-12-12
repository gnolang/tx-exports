package gnoswap_twap

import "errors"

var (
	ErrNilReader       = errors.New("gnoswap_twap: pool oracle reader cannot be nil")
	ErrInvalidPoolCfg  = errors.New("gnoswap_twap: invalid pool configuration")
	ErrPoolNotBound    = errors.New("gnoswap_twap: feed has no registered GnoSwap pool")
)

// PoolOracleReader matches GnoSwap's live pool realm oracle interface (`gno.land/r/gnoswap/pool.OracleConsult`).
type PoolOracleReader interface {
	OracleConsult(poolPath string, secondsAgo uint32) (meanTick int32, harmonicLiquidity string, err error)
}

// PoolConfig configures how a GnoSwap pool's cumulative tick maps to an AstroOracle USD feed.
type PoolConfig struct {
	PoolPath       string
	Token0Decimals uint8
	Token1Decimals uint8
	OutDecimals    uint8
	Invert         bool   // Set true when USD/quote token is token0 instead of token1
	MinLiquidity   string // Optional minimum harmonic mean liquidity (base-10 uint string) required to trust TWAP
}

// Adapter implements `oracle.TWAPSource` backed by GnoSwap CLMM `OracleConsult`.
type Adapter struct {
	reader PoolOracleReader
	pools  map[string]PoolConfig
}

// NewAdapter constructs an Adapter around a GnoSwap pool oracle reader.
func NewAdapter(reader PoolOracleReader) *Adapter {
	return &Adapter{
		reader: reader,
		pools:  make(map[string]PoolConfig),
	}
}

// RegisterPool binds a GnoSwap canonical poolPath to feedID.
func (a *Adapter) RegisterPool(feedID string, cfg PoolConfig) error {
	if a.reader == nil {
		return ErrNilReader
	}
	if feedID == "" || cfg.PoolPath == "" || cfg.OutDecimals == 0 {
		return ErrInvalidPoolCfg
	}
	if cfg.MinLiquidity != "" {
		if _, ok := CmpUintDec(cfg.MinLiquidity, "0"); !ok {
			return ErrInvalidPoolCfg
		}
	}
	a.pools[feedID] = cfg
	return nil
}

// RemovePool unbinds feedID from this adapter.
func (a *Adapter) RemovePool(feedID string) {
	delete(a.pools, feedID)
}

// GetTWAP satisfies `oracle.TWAPSource`. Returns (0, false) if pool lookup fails or liquidity is below floor,
// matching `checkTWAPSanity` soft-bypass semantics when DEX pool history is unavailable.
func (a *Adapter) GetTWAP(feedID string, windowSec int64) (uint64, bool) {
	if a == nil || a.reader == nil || windowSec <= 0 || windowSec > int64(^uint32(0)) {
		return 0, false
	}
	cfg, ok := a.pools[feedID]
	if !ok {
		return 0, false
	}

	meanTick, harmonicLiq, err := a.reader.OracleConsult(cfg.PoolPath, uint32(windowSec))
	if err != nil {
		return 0, false
	}
	if cfg.MinLiquidity != "" {
		cmp, valid := CmpUintDec(harmonicLiq, cfg.MinLiquidity)
		if !valid || cmp < 0 {
			return 0, false
		}
	}

	price, err := TickToPrice(meanTick, cfg.Token0Decimals, cfg.Token1Decimals, cfg.OutDecimals, cfg.Invert)
	if err != nil || price == 0 {
		return 0, false
	}
	return price, true
}
