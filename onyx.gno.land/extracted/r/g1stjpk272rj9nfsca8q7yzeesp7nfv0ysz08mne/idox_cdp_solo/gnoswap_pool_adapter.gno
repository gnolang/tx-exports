package idox_cdp_solo

import (
	"errors"

	gnspool "gno.land/r/gnoswap/pool"
)

const (
	WugnotTokenKey       = "gno.land/r/gnoland/wugnot.wugnot"
	DefaultTWAPWindowSec = uint32(600) // 10-minute native GnoSwap TWAP window
	MinNativeCardinality = uint16(8)   // Minimum observation slots required to trust OracleConsult
)

// GnoSwapPoolTickReader bridges r/gnoswap/pool spot ticks and token0/token1 orientation
// into the self-maintained GnoSwapTWAPOracle ring buffer.
type GnoSwapPoolTickReader struct {
	QuoteTokenKey string // defaults to WugnotTokenKey
}

var _ GnoSwapPoolReader = (*GnoSwapPoolTickReader)(nil)

func (r *GnoSwapPoolTickReader) quoteKey() string {
	if r.QuoteTokenKey != "" {
		return r.QuoteTokenKey
	}
	return WugnotTokenKey
}

func (r *GnoSwapPoolTickReader) GetSpotTick(poolPath string) (int32, error) {
	if !gnspool.ExistsPoolPath(poolPath) {
		return 0, errors.New("gnoswap pool path does not exist")
	}
	return gnspool.GetSlot0Tick(poolPath)
}

func (r *GnoSwapPoolTickReader) IsQuoteToken0(poolPath string) (bool, error) {
	if !gnspool.ExistsPoolPath(poolPath) {
		return false, errors.New("gnoswap pool path does not exist")
	}
	q := r.quoteKey()
	t0, err := gnspool.GetToken0Path(poolPath)
	if err != nil {
		return false, err
	}
	if t0 == q {
		return true, nil
	}
	t1, err := gnspool.GetToken1Path(poolPath)
	if err != nil {
		return false, err
	}
	if t1 == q {
		return false, nil
	}
	return false, errors.New("pool does not contain quote token (" + q + ")")
}

// GnoSwapHybridTWAPOracle uses r/gnoswap/pool.OracleConsult when the pool's native
// ObservationCardinality >= MinNativeCardinality, and falls back cleanly to the
// self-maintained ring buffer (Fallback) for pools with low cardinality (e.g. 1).
type GnoSwapHybridTWAPOracle struct {
	QuoteTokenKey string
	WindowSec     uint32
	Fallback      *GnoSwapTWAPOracle
	reader        *GnoSwapPoolTickReader
}

var _ LPPriceOracle = (*GnoSwapHybridTWAPOracle)(nil)

func NewGnoSwapHybridTWAPOracle(windowSec uint32) *GnoSwapHybridTWAPOracle {
	if windowSec == 0 {
		windowSec = DefaultTWAPWindowSec
	}
	reader := &GnoSwapPoolTickReader{QuoteTokenKey: WugnotTokenKey}
	return &GnoSwapHybridTWAPOracle{
		QuoteTokenKey: WugnotTokenKey,
		WindowSec:     windowSec,
		Fallback:      NewGnoSwapTWAPOracle(reader),
		reader:        reader,
	}
}

func (o *GnoSwapHybridTWAPOracle) ValueFullRangeLP(poolPath string, liquidity int64) (int64, error) {
	if !gnspool.ExistsPoolPath(poolPath) {
		return 0, errors.New("gnoswap pool path does not exist")
	}

	slot0 := gnspool.GetSlot0(poolPath)
	if slot0.ObservationCardinality() < MinNativeCardinality {
		// Pool has too few native oracle slots; use our block-weighted ring buffer.
		return o.Fallback.ValueFullRangeLP(poolPath, liquidity)
	}

	twapTick, _, err := gnspool.OracleConsult(poolPath, o.WindowSec)
	if err != nil {
		return o.Fallback.ValueFullRangeLP(poolPath, liquidity)
	}

	spotTick := slot0.Tick()
	drift := spotTick - twapTick
	if drift < 0 {
		drift = -drift
	}
	if drift > MaxSpotDriftTick {
		return 0, errors.New("spot-vs-TWAP drift exceeded circuit breaker")
	}

	quoteIsToken0, err := o.reader.IsQuoteToken0(poolPath)
	if err != nil {
		return 0, err
	}
	effectiveTick := twapTick
	if quoteIsToken0 {
		effectiveTick = -twapTick
	}
	return ValueFullRangeAtTick(liquidity, effectiveTick)
}

// ValidatePoolFullRange confirms ticks match the exact full-range bounds for poolPath's fee tier.
func ValidatePoolFullRange(poolPath string, tickLower, tickUpper int32) error {
	spacing, err := gnspool.GetTickSpacing(poolPath)
	if err != nil {
		return err
	}
	minT, maxT, ok := FullRangeBoundsForSpacing(spacing)
	if !ok || tickLower != minT || tickUpper != maxT {
		return errors.New("ticks do not match full-range bounds for pool tick spacing")
	}
	return nil
}

func (o *GnoSwapHybridTWAPOracle) PokeTWAP(poolPath string) (bool, error) {
	return o.Fallback.PokeTWAP(poolPath)
}

// InitLiveGnoSwapOracle permanently locks GnoSwapHybridTWAPOracle via a CLI-friendly entrypoint.
func InitLiveGnoSwapOracle(cur realm, windowSec uint32) {
	LockAdapters(cur, nil, NewGnoSwapHybridTWAPOracle(windowSec))
}
