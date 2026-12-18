package pamm

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"chain/runtime/unsafe"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/feehook"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
)

// Fee administrator state. The market realm owns the fee policy of every market
// pool, because it is the realm that registers pools and pushes the market
// lifecycle into them. PMFeeHook.sol keeps the same configuration with its
// owner, its default config, and its per market overrides. The account that
// deploys the realm is the fee administrator, and SetFeeAdmin hands the role
// over.
var (
	feeAdmin      address
	defaultFeeCfg feehook.Config
	feeConfigs    *avl.Tree // marketId -> feehook.Config
)

func init() {
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the realm.
	feeAdmin = unsafe.OriginCaller()
	chain.Emit("FeeAdminSet", "admin", feeAdmin.String())
}

func feeConfigsInit() {
	if feeConfigs == nil {
		feeConfigs = avl.NewTree()
	}
}

// FeeAdmin returns the fee administrator.
func FeeAdmin() address {
	return feeAdmin
}

// SetFeeAdmin hands the fee configuration to a new administrator, which must be
// a canonical address.
func SetFeeAdmin(cur realm, next address) {
	requireFeeAdmin()
	errors.RequireAddress("fee admin", next)
	feeAdmin = next
	chain.Emit("FeeAdminSet", "admin", next.String())
}

func requireFeeAdmin() {
	if unsafe.PreviousRealm().Address() != feeAdmin {
		errors.Fail(errors.Unauthorized, "caller is not the fee admin")
	}
}

// validateConfig rejects a policy that could not be evaluated.
func validateConfig(cfg feehook.Config) {
	if cfg.MinFeeBps < 0 || cfg.MaxFeeBps < 0 || cfg.MaxSkewFeeBps < 0 || cfg.AsymmetricFeeBps < 0 {
		errors.Fail(errors.State, "negative fee")
	}
	if cfg.MinFeeBps > cfg.MaxFeeBps {
		errors.Fail(errors.State, "minimum fee above maximum fee")
	}
	if cfg.FeeCapBps < cfg.MaxFeeBps || cfg.FeeCapBps > math.BPS {
		errors.Fail(errors.State, "fee cap outside the configured fees")
	}
	if cfg.CloseWindow < 0 || cfg.CloseWindowFeeBps < 0 || cfg.CloseWindowFeeBps > math.BPS {
		errors.Fail(errors.Validation, "invalid close window fee")
	}
	if cfg.MaxPriceImpactBps < 0 || cfg.MaxPriceImpactBps > math.BPS {
		errors.Fail(errors.PriceImpact, "invalid price impact limit")
	}
	if cfg.BootstrapWindow < 0 || cfg.VolatilityWindow < 0 || cfg.VolatilityFeeBps < 0 {
		errors.Fail(errors.Validation, "invalid window")
	}
}

// SetDefaultFeeConfig replaces the policy that markets without an override use,
// and pushes it into their pools.
func SetDefaultFeeConfig(cur realm, cfg feehook.Config) {
	requireFeeAdmin()
	validateConfig(cfg)
	defaultFeeCfg = cfg
	markets.Iterate("", "", func(key string, value any) bool {
		if feeConfigs != nil && feeConfigs.Has(key) {
			return false
		}
		pushPolicy(cur, key, cfg)
		return false
	})
	chain.Emit("DefaultFeeConfigSet", "minFee", math.FormatI64(cfg.MinFeeBps),
		"maxFee", math.FormatI64(cfg.MaxFeeBps), "cap", math.FormatI64(cfg.FeeCapBps))
}

// SetMarketFeeConfig gives one market its own policy and pushes it into every
// pool the market uses.
func SetMarketFeeConfig(cur realm, marketId string, cfg feehook.Config) {
	requireFeeAdmin()
	validateConfig(cfg)
	getMarket(marketId)
	feeConfigsInit()
	feeConfigs.Set(marketId, cfg)
	pushPolicy(cur, marketId, cfg)
	chain.Emit("MarketFeeConfigSet", "marketId", marketId, "minFee", math.FormatI64(cfg.MinFeeBps),
		"maxFee", math.FormatI64(cfg.MaxFeeBps), "cap", math.FormatI64(cfg.FeeCapBps))
}

// ClearMarketFeeConfig removes the override of a market so that it falls back to
// the default policy.
func ClearMarketFeeConfig(cur realm, marketId string) {
	requireFeeAdmin()
	feeConfigsInit()
	feeConfigs.Remove(marketId)
	pushPolicy(cur, marketId, feeDefaultConfig())
	chain.Emit("MarketFeeConfigCleared", "marketId", marketId)
}

// AdjustBootstrapStart rebases the launch fee window of the pools of a market.
func AdjustBootstrapStart(cur realm, marketId, feeId string, start int64) {
	requireFeeAdmin()
	getMarket(marketId)
	if feeId == "" {
		feeId = canonicalFeeId(marketId)
	}
	_, _, _, poolId := PoolKey(marketId, feeId)
	amm.SetBootstrapStart(cross(cur), poolId, start)
	chain.Emit("BootstrapStartAdjusted", "marketId", marketId, "poolId", poolId,
		"start", math.FormatI64(start))
}

// canonicalFeeId returns the fee id of the first pool of a market.
func canonicalFeeId(marketId string) string {
	ids := feeList(marketId)
	if len(ids) == 0 {
		return "30"
	}
	return ids[0]
}

// pushPolicy writes a policy into every pool of a market.
func pushPolicy(cur realm, marketId string, cfg feehook.Config) {
	for _, feeId := range feeList(marketId) {
		_, _, _, poolId := PoolKey(marketId, feeId)
		if amm.Exists(poolId) {
			amm.SetPolicy(cross(cur), poolId, cfg)
		}
	}
}

// feeDefaultConfig returns the configured default policy, or the constructor
// defaults of the source hook.
func feeDefaultConfig() feehook.Config {
	zero := feehook.Config{}
	if defaultFeeCfg == zero {
		return feehook.DefaultConfig()
	}
	return defaultFeeCfg
}

// GetDefaultFeeConfig returns the policy of markets without an override.
func GetDefaultFeeConfig() feehook.Config {
	return feeDefaultConfig()
}

// GetMarketFeeConfig returns the policy of a market.
func GetMarketFeeConfig(marketId string) feehook.Config {
	feeConfigsInit()
	v := feeConfigs.Get(marketId)
	if v == nil {
		return feeDefaultConfig()
	}
	return v.(feehook.Config)
}

// HasMarketFeeConfig reports whether a market carries its own policy.
func HasMarketFeeConfig(marketId string) bool {
	feeConfigsInit()
	return feeConfigs.Has(marketId)
}

// GetCloseWindow returns the close window of the market policy in seconds.
func GetCloseWindow(marketId string) int64 {
	return GetMarketFeeConfig(marketId).CloseWindow
}

// GetPoolState returns the reserves, the probability, the live fee, and the LP
// supply of the market pool in one call.
func GetPoolState(marketId, feeId string, now int64) (
	*uint256.Uint, *uint256.Uint, int64, int64, *uint256.Uint) {
	if feeId == "" {
		feeId = canonicalFeeId(marketId)
	}
	_, _, _, poolId := PoolKey(marketId, feeId)
	return amm.PoolState(poolId, now)
}

// GetMarketStatus reports whether a market is open and whether trading is
// halted by its policy right now.
func GetMarketStatus(marketId string, now int64) (bool, bool) {
	open := TradingOpen(marketId)
	if !open {
		return false, true
	}
	feeId := canonicalFeeId(marketId)
	_, _, _, poolId := PoolKey(marketId, feeId)
	if !amm.Exists(poolId) {
		return true, false
	}
	fee := amm.CurrentFeeBps(poolId, now)
	return true, fee > math.BPS
}
