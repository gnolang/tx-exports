// Package perprisk implements fail-closed eligibility verification,
// dynamic Open Interest capping, and stale-oracle / depth-floor circuit breakers
// for Astro Perpetual Micro-Perp markets (#6).
package perprisk

import (
	"errors"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
)

type GateParams struct {
	MinQuoteDepth        int64
	MinOracleAgeBlocks   int64
	MaxOracleStaleBlocks int64
	MinObsCount          int64
	MaxSpotTwapDevBps    int64
	MinLockedBps         int64
	OICapBpsOfDepth      int64
	HardMaxOI            int64
	MaxLeverageX         int64
	InitMarginBps        int64
	MaintMarginBps       int64
	PauseDepthBpsOfMin   int64
	SyncHysteresisBps    int64
}

type Snapshot struct {
	ListedDEX         bool
	NowHeight         int64
	CirculatingTokens int64
	LockedTokens      int64
	LPLocked          bool
	Oracle            astroiface.OracleTWAP
}

type RiskAction struct {
	ShouldReduceOnly bool
	Reason           string
	NextOICap        int64
	ShouldUpdateCap  bool
}

func DefaultGateParams() GateParams {
	return GateParams{
		MinQuoteDepth:        25000000000,  // 25,000 quote units (6 decimals)
		MinOracleAgeBlocks:   43200,        // ~24h @ 2s blocks
		MaxOracleStaleBlocks: 300,          // ~10m @ 2s blocks
		MinObsCount:          48,           // min TWAP observations
		MaxSpotTwapDevBps:    500,          // <= 5% spot-vs-TWAP deviation
		MinLockedBps:         1000,         // >= 10% circulating locked if LP not locked
		OICapBpsOfDepth:      2000,         // OI <= 20% of pool quote depth
		HardMaxOI:            250000000000, // 250,000 quote units hard ceiling
		MaxLeverageX:         3,
		InitMarginBps:        3333,
		MaintMarginBps:       1500,
		PauseDepthBpsOfMin:   6000, // Pause if depth < 60% of MinQuoteDepth
		SyncHysteresisBps:    1000, // 10% hysteresis for OI cap updates
	}
}

func ValidateGateParams(p GateParams) error {
	if p.MinQuoteDepth <= 0 || p.MinOracleAgeBlocks <= 0 || p.MaxOracleStaleBlocks <= 0 || p.MinObsCount <= 0 {
		return errors.New("perprisk: thresholds must be positive")
	}
	if p.MaxSpotTwapDevBps <= 0 || p.MaxSpotTwapDevBps > astroiface.BPS {
		return errors.New("perprisk: invalid deviation bps")
	}
	if p.MinLockedBps < 0 || p.MinLockedBps > astroiface.BPS {
		return errors.New("perprisk: invalid locked bps")
	}
	if p.OICapBpsOfDepth <= 0 || p.OICapBpsOfDepth > astroiface.BPS || p.HardMaxOI <= 0 {
		return errors.New("perprisk: invalid OI cap params")
	}
	if p.MaxLeverageX <= 0 || p.MaxLeverageX > astroiface.MaxMicroPerpLeverage {
		return errors.New("perprisk: max leverage exceeds cap")
	}
	if p.InitMarginBps < astroiface.MinMicroPerpInitMarginBps || p.MaintMarginBps < astroiface.MinMicroPerpMaintMarginBps || p.MaintMarginBps >= p.InitMarginBps {
		return errors.New("perprisk: invalid margin params")
	}
	if p.PauseDepthBpsOfMin <= 0 || p.PauseDepthBpsOfMin > astroiface.BPS || p.SyncHysteresisBps < 0 || p.SyncHysteresisBps > astroiface.BPS {
		return errors.New("perprisk: invalid circuit breaker bps")
	}
	return nil
}

func absDiff(a, b int64) int64 {
	if a >= b {
		return a - b
	}
	return b - a
}

// CheckEligibility enforces all 5 hard requirements before a Micro-Perp market can open.
func CheckEligibility(s Snapshot, p GateParams) error {
	if err := ValidateGateParams(p); err != nil {
		return err
	}
	if !s.ListedDEX {
		return errors.New("perprisk: token not listed on DEX")
	}
	if err := astroiface.ValidateOracleTWAP(s.Oracle); err != nil {
		return err
	}
	if s.Oracle.QuoteDepth < p.MinQuoteDepth {
		return errors.New("perprisk: pool quote depth below minimum")
	}
	if s.NowHeight < s.Oracle.LastH || s.NowHeight-s.Oracle.FirstH < p.MinOracleAgeBlocks {
		return errors.New("perprisk: oracle feed too young")
	}
	if s.NowHeight-s.Oracle.LastH > p.MaxOracleStaleBlocks {
		return errors.New("perprisk: oracle feed stale")
	}
	if s.Oracle.ObsCount < p.MinObsCount {
		return errors.New("perprisk: insufficient oracle observations")
	}

	devAllowed := ammmath.MulDiv(s.Oracle.PriceE12, p.MaxSpotTwapDevBps, astroiface.BPS)
	if absDiff(s.Oracle.SpotE12, s.Oracle.PriceE12) > devAllowed {
		return errors.New("perprisk: spot diverges > max deviation from TWAP")
	}

	if !s.LPLocked {
		if s.CirculatingTokens <= 0 || s.LockedTokens < 0 {
			return errors.New("perprisk: invalid supply lock state")
		}
		minLocked := ammmath.MulDivCeil(s.CirculatingTokens, p.MinLockedBps, astroiface.BPS)
		if s.LockedTokens < minLocked {
			return errors.New("perprisk: insufficient locked commitment")
		}
	}
	return nil
}

func ComputeDynamicOICap(quoteDepth int64, p GateParams) int64 {
	if quoteDepth <= 0 {
		return 0
	}
	if err := ValidateGateParams(p); err != nil {
		panic(err.Error())
	}
	scaled := ammmath.MulDiv(quoteDepth, p.OICapBpsOfDepth, astroiface.BPS)
	if scaled > p.HardMaxOI {
		return p.HardMaxOI
	}
	return scaled
}

// EvaluateCircuitBreaker deterministically decides reduce-only protection and OI cap syncs.
func EvaluateCircuitBreaker(s Snapshot, currentOICap int64, p GateParams) RiskAction {
	if err := ValidateGateParams(p); err != nil {
		return RiskAction{ShouldReduceOnly: true, Reason: "invalid_gate_params"}
	}
	if err := astroiface.ValidateOracleTWAP(s.Oracle); err != nil {
		return RiskAction{ShouldReduceOnly: true, Reason: "oracle_stale_or_invalid"}
	}
	if s.NowHeight < s.Oracle.LastH || s.NowHeight-s.Oracle.LastH > p.MaxOracleStaleBlocks {
		return RiskAction{ShouldReduceOnly: true, Reason: "oracle_stale_or_invalid"}
	}
	depthFloor := ammmath.MulDiv(p.MinQuoteDepth, p.PauseDepthBpsOfMin, astroiface.BPS)
	if s.Oracle.QuoteDepth < depthFloor {
		return RiskAction{ShouldReduceOnly: true, Reason: "liquidity_below_floor"}
	}

	nextCap := ComputeDynamicOICap(s.Oracle.QuoteDepth, p)
	shouldUpdate := false
	if currentOICap <= 0 {
		shouldUpdate = nextCap > 0
	} else {
		threshold := ammmath.MulDivCeil(currentOICap, p.SyncHysteresisBps, astroiface.BPS)
		if absDiff(nextCap, currentOICap) >= threshold {
			shouldUpdate = true
		}
	}
	return RiskAction{
		ShouldReduceOnly: false,
		NextOICap:        nextCap,
		ShouldUpdateCap:  shouldUpdate,
	}
}

func BuildMicroPerpConfig(tokenKey, quoteKey, marginAssetKey string, s Snapshot, p GateParams) (astroiface.MicroPerpConfig, error) {
	if err := CheckEligibility(s, p); err != nil {
		return astroiface.MicroPerpConfig{}, err
	}
	cfg := astroiface.MicroPerpConfig{
		TokenKey:              tokenKey,
		OracleQuoteKey:        quoteKey,
		MarginAssetKey:        marginAssetKey,
		MaxLeverageX:          p.MaxLeverageX,
		InitMarginBps:         p.InitMarginBps,
		MaintMarginBps:        p.MaintMarginBps,
		MaxOIQuote:            ComputeDynamicOICap(s.Oracle.QuoteDepth, p),
		IsolatedInsuranceOnly: true,
	}
	if err := astroiface.ValidateMicroPerpConfig(cfg, marginAssetKey); err != nil {
		return astroiface.MicroPerpConfig{}, err
	}
	return cfg, nil
}
