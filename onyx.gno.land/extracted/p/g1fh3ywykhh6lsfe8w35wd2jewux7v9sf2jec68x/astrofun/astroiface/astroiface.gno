// Package astroiface defines typed data contracts, interfaces, and fail-closed
// risk validators between astrofun realms and the 5 Astro ecosystem modules:
// Astro Stable (QuoteAsset), Astro Lock, Astro Oracle, Astro Perpetual, and Astro Lending.
//
// SECURITY MODEL (Gno 0.9):
// Pure packages never accept untrusted caller-supplied implementations of these interfaces.
// Production realms must store canonical adapter instances registered by the two-step
// registry admin under r/astrofun/adapters/*, bridging cur realm explicitly at call sites.
package astroiface

import "errors"

const (
	BPS        int64 = 10000
	PriceScale int64 = 1000000000000 // 1e12 fixed-point price scale

	MaxMicroPerpLeverage       int64 = 3
	MinMicroPerpInitMarginBps  int64 = 3333
	MinMicroPerpMaintMarginBps int64 = 1500

	MaxIsolatedLTVBps          int64 = 3500
	MaxIsolatedLiqThresholdBps int64 = 5000
)

type LockKind uint8

const (
	LockTime        LockKind = 1
	LockConditional LockKind = 2
)

type LockInfo struct {
	ID           string
	Kind         LockKind
	TokenKey     string
	Beneficiary  address
	Controller   address // Only milestone controller may release/burn LockConditional
	Amount       int64
	Released     int64
	Burned       int64
	StartHeight  int64
	UnlockHeight int64 // ExpireHeight for LockConditional
}

// OracleTWAP represents integer-scaled time-weighted price and pool quote depth.
type OracleTWAP struct {
	PriceE12   int64
	SpotE12    int64
	QuoteDepth int64
	ObsCount   int64
	FirstH     int64
	LastH      int64
}

type MicroPerpConfig struct {
	TokenKey              string
	OracleQuoteKey        string
	MarginAssetKey        string
	MaxLeverageX          int64
	InitMarginBps         int64
	MaintMarginBps        int64
	MaxOIQuote            int64
	IsolatedInsuranceOnly bool
}

type IsolatedLendingConfig struct {
	CollateralTokenKey string
	BorrowAssetKey     string
	MaxLTVBps          int64
	LiqThresholdBps    int64
	DebtCeilingQuote   int64
	IsolatedOnly       bool
}

// QuoteAsset normalizes WUGNOT and Astro Stable quote tokens for Astro Fun curves.
// Mutating methods accept `rlm realm` (non-first realm parameter, matching grc20.Teller)
// so canonical cross-realm adapters can execute cross(rlm) cleanly.
type QuoteAsset interface {
	Key() string
	Symbol() string
	Decimals() int
	BalanceOf(owner address) int64
	Allowance(owner, spender address) int64
	Transfer(to address, amount int64, rlm realm) error
	TransferFrom(from, to address, amount int64, rlm realm) error
}

// AstroLock abstracts time-locked (#3) and conditional KPI (#4) token custody.
type AstroLock interface {
	CreateTimeLock(tokenKey string, beneficiary address, amount, unlockHeight int64, tag string, rlm realm) (string, error)
	CreateConditionalLock(tokenKey string, beneficiary, controller address, amount, expireHeight int64, rlm realm) (string, error)
	ReleaseConditional(lockID string, amount int64, rlm realm) error
	BurnConditional(lockID string, amount int64, rlm realm) error
	GetLock(lockID string) (LockInfo, bool)
	TotalLockedByToken(tokenKey string) int64
}

// AstroOracle provides manipulation-resistant multi-window TWAP feeds and pool quote depth.
type AstroOracle interface {
	RegisterPoolFeed(tokenKey, quoteKey, poolPath string, rlm realm) error
	GetTWAP(tokenKey, quoteKey string, windowBlocks int64) (OracleTWAP, bool)
}

// AstroPerpetual manages isolated low-leverage perpetual markets margined in Astro Stable.
type AstroPerpetual interface {
	CreateMicroMarket(cfg MicroPerpConfig, rlm realm) (string, error)
	UpdateOpenInterestCap(perpID string, maxOIQuote int64, rlm realm) error
	SetReduceOnly(perpID string, reduceOnly bool, reason string, rlm realm) error
	MarketExists(tokenKey string) (string, bool)
}

// AstroLending manages isolated lending markets for qualified graduated tokens.
type AstroLending interface {
	ProposeIsolatedMarket(cfg IsolatedLendingConfig, rlm realm) (string, error)
	GetDebtStats(tokenKey string) (active bool, totalDebtQuote, debtCeilingQuote int64)
}

// ValidateOracleTWAP enforces strictly positive price/depth and monotonic observation heights.
func ValidateOracleTWAP(o OracleTWAP) error {
	if o.PriceE12 <= 0 || o.SpotE12 <= 0 {
		return errors.New("astroiface: oracle price must be positive")
	}
	if o.QuoteDepth <= 0 {
		return errors.New("astroiface: oracle quote depth must be positive")
	}
	if o.ObsCount <= 0 {
		return errors.New("astroiface: oracle observation count must be positive")
	}
	if o.FirstH <= 0 || o.LastH < o.FirstH {
		return errors.New("astroiface: invalid oracle height range")
	}
	return nil
}

// ValidateMicroPerpConfig fails closed unless leverage, margin asset, and insurance isolation pass.
func ValidateMicroPerpConfig(cfg MicroPerpConfig, requiredMarginKey string) error {
	if cfg.TokenKey == "" || cfg.OracleQuoteKey == "" || cfg.MarginAssetKey == "" {
		return errors.New("astroiface: empty micro-perp asset key")
	}
	if !cfg.IsolatedInsuranceOnly {
		return errors.New("astroiface: micro-perp must use isolated insurance")
	}
	if requiredMarginKey != "" && cfg.MarginAssetKey != requiredMarginKey {
		return errors.New("astroiface: micro-perp margin must match Astro Stable key")
	}
	if cfg.MarginAssetKey == cfg.TokenKey {
		return errors.New("astroiface: cannot margin micro-perp with meme token itself")
	}
	if cfg.MaxLeverageX <= 0 || cfg.MaxLeverageX > MaxMicroPerpLeverage {
		return errors.New("astroiface: micro-perp leverage out of bounds")
	}
	if cfg.InitMarginBps < MinMicroPerpInitMarginBps || cfg.InitMarginBps > BPS {
		return errors.New("astroiface: init margin bps out of bounds")
	}
	if cfg.MaintMarginBps < MinMicroPerpMaintMarginBps || cfg.MaintMarginBps >= cfg.InitMarginBps {
		return errors.New("astroiface: maint margin bps invalid")
	}
	if cfg.MaxOIQuote <= 0 {
		return errors.New("astroiface: max OI quote must be positive")
	}
	return nil
}

// ValidateIsolatedLendingConfig enforces isolated pools and conservative LTV/liquidation bounds.
func ValidateIsolatedLendingConfig(cfg IsolatedLendingConfig) error {
	if cfg.CollateralTokenKey == "" || cfg.BorrowAssetKey == "" {
		return errors.New("astroiface: empty lending asset key")
	}
	if cfg.CollateralTokenKey == cfg.BorrowAssetKey {
		return errors.New("astroiface: collateral and borrow assets must differ")
	}
	if !cfg.IsolatedOnly {
		return errors.New("astroiface: lending pool must be isolated")
	}
	if cfg.MaxLTVBps <= 0 || cfg.MaxLTVBps > MaxIsolatedLTVBps {
		return errors.New("astroiface: max LTV bps out of bounds")
	}
	if cfg.LiqThresholdBps <= cfg.MaxLTVBps || cfg.LiqThresholdBps > MaxIsolatedLiqThresholdBps {
		return errors.New("astroiface: liquidation threshold bps invalid")
	}
	if cfg.DebtCeilingQuote <= 0 {
		return errors.New("astroiface: debt ceiling must be positive")
	}
	return nil
}
