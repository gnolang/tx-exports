// Package engine implements AstroPerp's isolated-margin perpetual futures engine
// with 2-phase commit-reveal Market orders, Limit/TP/SL conditional orders,
// batch execution & liquidation, continuous skew funding, and dual collateral (aUSDC + ugnot).
package engine

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/fp"
	"gno.land/p/nym-astro000/astroperp_v2/math"
	"gno.land/p/nym-astro000/astroperp_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astroperp_v3/lp_vault"
	"gno.land/r/nym-astro000/astroperp_v2/oracle_adapter"
)

const (
	DefaultInitialAdmin          = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultMinExecFeeUgnot       = uint64(1_200_000) // 1.20 GNOT (covers 1.0 GNOT keeper gas + margin)
	DefaultCowFeeDiscountBps     = uint64(5000)      // 50% fee discount on CoW-matched volume
	MaxCowFeeDiscountBps         = uint64(8000)      // protocol always retains at least 20% of taker fee
	DefaultPnLShareBps           = uint64(1500)      // 15% of positive realized PnL on PNL_SHARE closes
	MaxPnLShareBps               = uint64(5000)      // max 50% profit-share cap
	DefaultPnLShareMinHoldSec    = int64(300)        // 300s min-hold guard before zero-fee losing close applies
	MaxPnLShareMinHoldSec        = int64(86400)      // 24h max min-hold cap
	DefaultPnLShareMaxSkewBps    = uint64(2500)      // 25% of SkewScaleUSD cap for PNL_SHARE skew-increasing opens
	DefaultLossRebateMinHoldSec  = int64(300)        // 300s min-hold before loss rebate applies
	MaxCounterSkewRebateBps      = uint64(50)        // max 0.50% maker rebate on counter-skew opens
	MaxLossRebateBps             = uint64(5000)      // max 50% partial realized-loss rebate
	MaxLossRebateMinHoldSec      = int64(86400)      // 24h cap for loss rebate min-hold guard
	MaxLossRebateFundingSplitBps = uint64(5000)      // max 50% funding diversion into lossRebateAusdc
	MinSoftLiqFactorBps          = uint64(10_001)    // > 1.0x MaintMarginBps when soft liquidation enabled
	MaxSoftLiqFactorBps          = uint64(30_000)    // max 3.0x MaintMarginBps
	MinSoftLiqCloseBps           = uint64(500)       // min 5% slice per soft liquidation step
	MaxSoftLiqCloseBps           = uint64(5_000)     // max 50% slice per soft liquidation step
	MaxMarketTickOffsetSec       = int64(10)         // tight oracle causal window for MARKET orders
	MaxAllowedLegSkewSec         = int64(5)          // max allowed |baseTs - quoteTs| for ratio markets
	MaxGrossUtilizationFactor    = uint64(2)         // gross OI limit = 2x max net utilization
	MaxMinExecFeeUgnot           = uint64(50_000_000) // max 50 GNOT min exec fee
	MaxFeedIDLen                 = 64
)

var (
	ErrUnauthorized      = errors.New("engine: unauthorized caller")
	ErrInvalidAddress    = errors.New("engine: invalid address")
	ErrNoPendingAdmin    = errors.New("engine: no pending admin")
	ErrPaused            = errors.New("engine: protocol is paused")
	ErrCloseOnly         = errors.New("engine: close-only mode active")
	ErrMarketExists      = errors.New("engine: market already registered")
	ErrMarketNotFound    = errors.New("engine: market not found")
	ErrInvalidConfig     = errors.New("engine: invalid market configuration")
	ErrInvalidOrder      = errors.New("engine: invalid order parameters")
	ErrOrderNotFound     = errors.New("engine: order not found")
	ErrPositionNotFound  = errors.New("engine: position not found")
	ErrTooEarly          = errors.New("engine: commit-reveal min block delay not satisfied")
	ErrOrderExpired      = errors.New("engine: order window expired")
	ErrFreeOptionCancel  = errors.New("engine: cannot cancel MARKET order before settle window expires")
	ErrSlippage          = errors.New("engine: execution price violates directional slippage limit")
	ErrLeverageExceeded  = errors.New("engine: position exceeds max leverage")
	ErrOICapExceeded     = errors.New("engine: market open interest cap exceeded")
	ErrUtilCapExceeded   = errors.New("engine: pool utilization cap exceeded")
	ErrTriggerNotMet     = errors.New("engine: conditional trigger price not met")
	ErrNotLiquidatable   = errors.New("engine: position is healthy")
	ErrInsufficientFee   = errors.New("engine: insufficient ugnot execution fee attached")
	ErrBatchTooLarge     = errors.New("engine: batch exceeds MaxBatchSize")
	ErrMissingPriceFeed     = errors.New("engine: missing packed price for active market")
	ErrRatioLegSkew         = errors.New("engine: ratio market oracle legs exceed max timestamp skew")
	ErrPnLShareDisabled     = errors.New("engine: pnl-share fee mode disabled or skew cap exceeded")
	ErrMathOverflow         = errors.New("engine: fixed-point math overflow")
	ErrUgnotOICapExceeded   = errors.New("engine: ugnot collateral open interest cap exceeded")
	ErrLPCommitRequired     = errors.New("engine: direct LP deposit/withdraw requires 2-phase commit queue")
	ErrLPRequestNotFound    = errors.New("engine: LP queue request not found")
	ErrRFQDisabled          = errors.New("engine: signed RFQ quotes disabled")
	ErrRFQMakerNotRegistered = errors.New("engine: RFQ maker key not registered")
	ErrInvalidRFQSignature  = errors.New("engine: invalid RFQ quote ed25519 signature")
	ErrRFQPriceDeviation    = errors.New("engine: RFQ quote exceeds oracle deviation band")
	ErrSelfTrade            = errors.New("engine: maker and taker cannot be the same address")
	ErrQuoteUsed            = errors.New("engine: RFQ quote nonce already filled")
	ErrQuoteCancelled       = errors.New("engine: RFQ quote cancelled or below min nonce")
)

type marketRecord struct {
	cfg   types.MarketConfig
	state types.MarketState
}

var (
	selfAddr    address
	selfPkgPath string
	vaultAddr   address

	admin        address
	pendingAdmin address
	guardian     address
	paused       bool
	pausedAt     int64
	closeOnly    bool

	minExecFeeUgnot      uint64
	pendingExecFeesUgnot uint64

	markets      avl.Tree // marketID -> *marketRecord
	marketIDs    []string
	positions    avl.Tree // PositionKey -> *types.Position
	orders       avl.Tree // OrderKey -> *types.Order
	nextOrderID  uint64
	recentTrades [types.MaxRecentTrades]types.TradeRecord
	tradeHead    int
	tradeCount   int
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPkgPath = cur.PkgPath()
	vaultAddr = lp_vault.SelfAddress()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	minExecFeeUgnot = DefaultMinExecFeeUgnot
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(ErrUnauthorized)
	}
}

func getMarket(marketID string) (*marketRecord, bool) {
	v := markets.Get(marketID)
	if v == nil {
		return nil, false
	}
	return v.(*marketRecord), true
}

func pushTrade(tr types.TradeRecord) {
	recentTrades[tradeHead] = tr
	tradeHead = (tradeHead + 1) % types.MaxRecentTrades
	if tradeCount < types.MaxRecentTrades {
		tradeCount++
	}
}

func sendUgnot(cur realm, to address, amt uint64) {
	if amt == 0 || !to.IsValid() {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: int64(amt)}})
}

// --- Governance ---

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := guardian
	guardian = addr
	chain.Emit("GuardianUpdated", "from", prev.String(), "to", addr.String())
}

func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("EmergencyPaused", "by", cur.Previous().Address().String())
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	now := time.Now().Unix()
	if p && !paused {
		pausedAt = now
	} else if !p && paused {
		if pausedAt > 0 && now > pausedAt {
			shift := now - pausedAt
			for _, id := range marketIDs {
				if rec, ok := getMarket(id); ok {
					rec.state.LastAccrualTime += shift
				}
			}
		}
		pausedAt = 0
	}
	paused = p
	chain.Emit("PausedSet", "paused", strconv.FormatBool(p))
}

func SetCloseOnly(cur realm, c bool) {
	assertAdmin(cur)
	closeOnly = c
	chain.Emit("CloseOnlySet", "close_only", strconv.FormatBool(c))
}

func SetMinExecFeeUgnot(cur realm, fee uint64) {
	assertAdmin(cur)
	if fee > MaxMinExecFeeUgnot {
		panic(ErrInvalidConfig)
	}
	minExecFeeUgnot = fee
	chain.Emit("MinExecFeeUpdated", "min_exec_fee_ugnot", strconv.FormatUint(fee, 10))
}

func SetVaultAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr != lp_vault.SelfAddress() {
		panic(ErrInvalidAddress)
	}
	vaultAddr = lp_vault.SelfAddress()
	chain.Emit("VaultAddressUpdated", "vault", vaultAddr.String())
}

func validateMarketCfg(cfg types.MarketConfig) {
	if strings.TrimSpace(cfg.MarketID) == "" || len(cfg.MarketID) > MaxFeedIDLen ||
		strings.TrimSpace(cfg.MarketID) != cfg.MarketID || strings.ContainsAny(cfg.MarketID, ":|\n") ||
		strings.TrimSpace(cfg.FeedID) == "" || len(cfg.FeedID) > MaxFeedIDLen ||
		strings.TrimSpace(cfg.FeedID) != cfg.FeedID || strings.ContainsAny(cfg.FeedID, ":|\n") {
		panic(ErrInvalidConfig)
	}
	if cfg.QuoteFeedID != "" {
		if strings.TrimSpace(cfg.QuoteFeedID) != cfg.QuoteFeedID ||
			len(cfg.QuoteFeedID) > MaxFeedIDLen ||
			strings.ContainsAny(cfg.QuoteFeedID, ":|\n") ||
			cfg.QuoteFeedID == cfg.FeedID ||
			cfg.MaxLegSkewSec <= 0 ||
			cfg.MaxLegSkewSec > MaxAllowedLegSkewSec ||
			cfg.MaxLegSkewSec > cfg.MaxTickOffsetSec {
			panic(ErrInvalidConfig)
		}
	} else if cfg.MaxLegSkewSec != 0 {
		panic(ErrInvalidConfig)
	}
	if cfg.MaxLeverageBps < fp.BpsScale || cfg.MaintMarginBps == 0 || cfg.MaintMarginBps >= fp.BpsScale ||
		cfg.TakerFeeBps > 500 || cfg.LiqBonusBps > 1000 || cfg.SkewScaleUSD == 0 ||
		cfg.CowFeeDiscountBps > MaxCowFeeDiscountBps ||
		cfg.PnLShareBps > MaxPnLShareBps || cfg.PnLShareMinHoldSec < 0 ||
		cfg.PnLShareMinHoldSec > MaxPnLShareMinHoldSec || cfg.PnLShareMaxSkewBps > fp.BpsScale ||
		cfg.CounterSkewFeeDiscountBps > fp.BpsScale ||
		cfg.CounterSkewMakerRebateBps > MaxCounterSkewRebateBps ||
		(cfg.CounterSkewMakerRebateBps > 0 && (cfg.CounterSkewFeeDiscountBps != fp.BpsScale || cfg.CounterSkewMakerRebateBps*2 > cfg.TakerFeeBps)) ||
		cfg.LossRebateBps > MaxLossRebateBps ||
		cfg.LossRebateMinHoldSec < 0 || cfg.LossRebateMinHoldSec > MaxLossRebateMinHoldSec ||
		cfg.LossRebateFundingSplitBps > MaxLossRebateFundingSplitBps ||
		cfg.MinDelayBlocks < 0 || cfg.MaxSettleWindowSec <= 0 || cfg.MaxTickOffsetSec <= 0 ||
		cfg.MaxTickOffsetSec > MaxMarketTickOffsetSec {
		panic(ErrInvalidConfig)
	}
	validateSoftLiqCfg(cfg)
	validateCowGuardCfg(cfg)
}

func RegisterMarket(
	cur realm,
	marketID string,
	feedID string,
	maxLeverageBps uint64,
	maintMarginBps uint64,
	takerFeeBps uint64,
	liqBonusBps uint64,
	skewScaleUSD uint64,
	maxFundingRatePerYearBps uint64,
	maxBorrowRatePerYearBps uint64,
	maxLongOIUSD uint64,
	maxShortOIUSD uint64,
	minOrderSizeUSD uint64,
	minDelayBlocks int64,
	maxTickOffsetSec int64,
	maxSettleWindowSec int64,
) {
	assertAdmin(cur)
	if markets.Has(marketID) {
		panic(ErrMarketExists)
	}
	cfg := types.MarketConfig{
		MarketID:                 marketID,
		FeedID:                   feedID,
		MaxLeverageBps:           maxLeverageBps,
		MaintMarginBps:           maintMarginBps,
		TakerFeeBps:              takerFeeBps,
		LiqBonusBps:              liqBonusBps,
		SkewScaleUSD:             skewScaleUSD,
		MaxFundingRatePerYearBps: maxFundingRatePerYearBps,
		MaxBorrowRatePerYearBps:  maxBorrowRatePerYearBps,
		MaxLongOIUSD:             maxLongOIUSD,
		MaxShortOIUSD:            maxShortOIUSD,
		MinOrderSizeUSD:          minOrderSizeUSD,
		MinDelayBlocks:           minDelayBlocks,
		MaxTickOffsetSec:         maxTickOffsetSec,
		MaxSettleWindowSec:       maxSettleWindowSec,
		CowFeeDiscountBps:        DefaultCowFeeDiscountBps,
		PnLShareBps:              DefaultPnLShareBps,
		PnLShareMinHoldSec:       DefaultPnLShareMinHoldSec,
		PnLShareMaxSkewBps:       DefaultPnLShareMaxSkewBps,
		LossRebateMinHoldSec:     DefaultLossRebateMinHoldSec,
	}
	validateMarketCfg(cfg)
	markets.Set(marketID, &marketRecord{
		cfg: cfg,
		state: types.MarketState{
			LastAccrualTime: time.Now().Unix(),
		},
	})
	marketIDs = append(marketIDs, marketID)
	chain.Emit("MarketRegistered", "market_id", marketID, "feed_id", feedID)
}

func UpdateMarketConfig(
	cur realm,
	marketID string,
	maxLeverageBps uint64,
	maintMarginBps uint64,
	takerFeeBps uint64,
	liqBonusBps uint64,
	skewScaleUSD uint64,
	maxFundingRatePerYearBps uint64,
	maxBorrowRatePerYearBps uint64,
	maxLongOIUSD uint64,
	maxShortOIUSD uint64,
	minOrderSizeUSD uint64,
	minDelayBlocks int64,
	maxTickOffsetSec int64,
	maxSettleWindowSec int64,
) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	cfg := rec.cfg
	cfg.MaxLeverageBps = maxLeverageBps
	cfg.MaintMarginBps = maintMarginBps
	cfg.TakerFeeBps = takerFeeBps
	cfg.LiqBonusBps = liqBonusBps
	cfg.SkewScaleUSD = skewScaleUSD
	cfg.MaxFundingRatePerYearBps = maxFundingRatePerYearBps
	cfg.MaxBorrowRatePerYearBps = maxBorrowRatePerYearBps
	cfg.MaxLongOIUSD = maxLongOIUSD
	cfg.MaxShortOIUSD = maxShortOIUSD
	cfg.MinOrderSizeUSD = minOrderSizeUSD
	cfg.MinDelayBlocks = minDelayBlocks
	cfg.MaxTickOffsetSec = maxTickOffsetSec
	cfg.MaxSettleWindowSec = maxSettleWindowSec
	validateMarketCfg(cfg)
	rec.cfg = cfg
	chain.Emit("MarketConfigUpdated", "market_id", marketID)
}

func SetMarketFlags(cur realm, marketID string, mPaused, mReduceOnly bool) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	rec.cfg.Paused = mPaused
	rec.cfg.ReduceOnly = mReduceOnly
	chain.Emit("MarketFlagsUpdated", "market_id", marketID, "paused", strconv.FormatBool(mPaused), "reduce_only", strconv.FormatBool(mReduceOnly))
}

func SetCowFeeDiscount(cur realm, marketID string, discountBps uint64) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if discountBps > MaxCowFeeDiscountBps {
		panic(ErrInvalidConfig)
	}
	rec.cfg.CowFeeDiscountBps = discountBps
	chain.Emit("CowConfigUpdated", "market_id", marketID, "cow_fee_discount_bps", strconv.FormatUint(discountBps, 10))
}

func RegisterRatioMarket(
	cur realm,
	marketID string,
	baseFeedID string,
	quoteFeedID string,
	maxLegSkewSec int64,
	maxLeverageBps uint64,
	maintMarginBps uint64,
	takerFeeBps uint64,
	liqBonusBps uint64,
	skewScaleUSD uint64,
	maxFundingRatePerYearBps uint64,
	maxBorrowRatePerYearBps uint64,
	maxLongOIUSD uint64,
	maxShortOIUSD uint64,
	minOrderSizeUSD uint64,
	minDelayBlocks int64,
	maxTickOffsetSec int64,
	maxSettleWindowSec int64,
) {
	assertAdmin(cur)
	if markets.Has(marketID) {
		panic(ErrMarketExists)
	}
	if strings.TrimSpace(quoteFeedID) == "" {
		panic(ErrInvalidConfig)
	}
	cfg := types.MarketConfig{
		MarketID:                 marketID,
		FeedID:                   baseFeedID,
		QuoteFeedID:              quoteFeedID,
		MaxLegSkewSec:            maxLegSkewSec,
		MaxLeverageBps:           maxLeverageBps,
		MaintMarginBps:           maintMarginBps,
		TakerFeeBps:              takerFeeBps,
		LiqBonusBps:              liqBonusBps,
		SkewScaleUSD:             skewScaleUSD,
		MaxFundingRatePerYearBps: maxFundingRatePerYearBps,
		MaxBorrowRatePerYearBps:  maxBorrowRatePerYearBps,
		MaxLongOIUSD:             maxLongOIUSD,
		MaxShortOIUSD:            maxShortOIUSD,
		MinOrderSizeUSD:          minOrderSizeUSD,
		MinDelayBlocks:           minDelayBlocks,
		MaxTickOffsetSec:         maxTickOffsetSec,
		MaxSettleWindowSec:       maxSettleWindowSec,
		CowFeeDiscountBps:        DefaultCowFeeDiscountBps,
		PnLShareBps:              DefaultPnLShareBps,
		PnLShareMinHoldSec:       DefaultPnLShareMinHoldSec,
		PnLShareMaxSkewBps:       DefaultPnLShareMaxSkewBps,
		LossRebateMinHoldSec:     DefaultLossRebateMinHoldSec,
	}
	validateMarketCfg(cfg)
	markets.Set(marketID, &marketRecord{
		cfg: cfg,
		state: types.MarketState{
			LastAccrualTime: time.Now().Unix(),
		},
	})
	marketIDs = append(marketIDs, marketID)
	chain.Emit(
		"MarketRegistered",
		"market_id", marketID,
		"feed_id", baseFeedID,
		"quote_feed_id", quoteFeedID,
		"max_leg_skew_sec", strconv.FormatInt(maxLegSkewSec, 10),
	)
}

func SetRatioMaxLegSkew(cur realm, marketID string, maxLegSkewSec int64) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if !rec.cfg.IsRatio() {
		panic(ErrInvalidConfig)
	}
	cfg := rec.cfg
	cfg.MaxLegSkewSec = maxLegSkewSec
	validateMarketCfg(cfg)
	rec.cfg = cfg
	chain.Emit("RatioLegSkewUpdated", "market_id", marketID, "max_leg_skew_sec", strconv.FormatInt(maxLegSkewSec, 10))
}

func SetPnLShareConfig(cur realm, marketID string, pnlShareBps uint64, minHoldSec int64, maxSkewBps uint64) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	cfg := rec.cfg
	cfg.PnLShareBps = pnlShareBps
	cfg.PnLShareMinHoldSec = minHoldSec
	cfg.PnLShareMaxSkewBps = maxSkewBps
	validateMarketCfg(cfg)
	rec.cfg = cfg
	chain.Emit(
		"PnLShareConfigUpdated",
		"market_id", marketID,
		"pnl_share_bps", strconv.FormatUint(pnlShareBps, 10),
		"pnl_share_min_hold_sec", strconv.FormatInt(minHoldSec, 10),
		"pnl_share_max_skew_bps", strconv.FormatUint(maxSkewBps, 10),
	)
}

func SetSkewIncentives(
	cur realm,
	marketID string,
	feeDiscountBps uint64,
	makerRebateBps uint64,
	lossRebateBps uint64,
	lossRebateMinHoldSec int64,
	fundingSplitBps uint64,
) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	cfg := rec.cfg
	cfg.CounterSkewFeeDiscountBps = feeDiscountBps
	cfg.CounterSkewMakerRebateBps = makerRebateBps
	cfg.LossRebateBps = lossRebateBps
	cfg.LossRebateMinHoldSec = lossRebateMinHoldSec
	cfg.LossRebateFundingSplitBps = fundingSplitBps
	validateMarketCfg(cfg)
	rec.cfg = cfg
	chain.Emit(
		"SkewIncentivesUpdated",
		"market_id", marketID,
		"fee_discount_bps", strconv.FormatUint(feeDiscountBps, 10),
		"maker_rebate_bps", strconv.FormatUint(makerRebateBps, 10),
		"loss_rebate_bps", strconv.FormatUint(lossRebateBps, 10),
		"loss_rebate_min_hold_sec", strconv.FormatInt(lossRebateMinHoldSec, 10),
		"funding_split_bps", strconv.FormatUint(fundingSplitBps, 10),
	)
}

func SetSoftLiqConfig(
	cur realm,
	marketID string,
	factorBps uint64,
	closeBps uint64,
	bonusBps uint64,
) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	cfg := rec.cfg
	cfg.SoftLiqFactorBps = factorBps
	cfg.SoftLiqCloseBps = closeBps
	cfg.SoftLiqBonusBps = bonusBps
	validateMarketCfg(cfg)
	rec.cfg = cfg
	chain.Emit(
		"SoftLiqConfigUpdated",
		"market_id", marketID,
		"soft_liq_factor_bps", strconv.FormatUint(factorBps, 10),
		"soft_liq_close_bps", strconv.FormatUint(closeBps, 10),
		"soft_liq_bonus_bps", strconv.FormatUint(bonusBps, 10),
	)
}

// --- Funding & Borrow Accrual ---

func bestEffortMarketPrice(cfg types.MarketConfig) uint64 {
	if !cfg.IsRatio() {
		if pd, ok := oracle_adapter.ReadLatestBestEffort(cfg.FeedID); ok && pd.Price > 0 {
			return pd.Price
		}
		return 0
	}
	basePD, bOk := oracle_adapter.ReadLatestBestEffort(cfg.FeedID)
	quotePD, qOk := oracle_adapter.ReadLatestBestEffort(cfg.QuoteFeedID)
	if bOk && qOk && basePD.Price > 0 && quotePD.Price > 0 {
		if cfg.MaxLegSkewSec <= 0 || absDiffInt64(basePD.Timestamp, quotePD.Timestamp) <= cfg.MaxLegSkewSec {
			if ratio, _, rOk := math.ComputeRatioPrice(basePD.Price, basePD.Timestamp, quotePD.Price, quotePD.Timestamp, cfg.MaxLegSkewSec); rOk {
				return ratio
			}
		}
	}
	return 0
}

func accrueMarket(rec *marketRecord, now int64) {
	accrueMarketWithMark(rec, bestEffortMarketPrice(rec.cfg), now)
}

func accrueMarketWithMark(rec *marketRecord, markPrice uint64, now int64) {
	if now <= rec.state.LastAccrualTime {
		return
	}
	elapsed := now - rec.state.LastAccrualTime
	// Conservative equity floor using pool aUSDC without open uPnL iteration
	poolEqUSD, _ := fp.Tokens6ToUsd8(lp_vault.LPPoolAusdc())
	dFL, dFS, dBL, dBS, ok := math.ComputeAccrualDeltasAtMark(rec.state, rec.cfg, poolEqUSD, markPrice, elapsed)
	if !ok {
		panic(ErrMathOverflow)
	}
	if !dFL.IsZero() {
		next, ok := rec.state.CumFundingLong.Add(dFL)
		if !ok {
			panic(ErrMathOverflow)
		}
		rec.state.CumFundingLong = next
	}
	if !dFS.IsZero() {
		next, ok := rec.state.CumFundingShort.Add(dFS)
		if !ok {
			panic(ErrMathOverflow)
		}
		rec.state.CumFundingShort = next
	}
	if !dBL.IsZero() {
		next, ov := rec.state.CumBorrowLong.Add(dBL)
		if ov {
			panic(ErrMathOverflow)
		}
		rec.state.CumBorrowLong = next
	}
	if !dBS.IsZero() {
		next, ov := rec.state.CumBorrowShort.Add(dBS)
		if ov {
			panic(ErrMathOverflow)
		}
		rec.state.CumBorrowShort = next
	}
	rec.state.LastAccrualTime = now
}

func SettleFunding(cur realm, marketID string) {
	_ = cur
	if paused {
		panic(ErrPaused)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	accrueMarket(rec, time.Now().Unix())
}

// --- Orders (2-Phase Commit-Reveal Market + Limit/TP/SL) ---

func CreateOrder(
	cur realm,
	marketID string,
	side string,
	orderType string,
	reduceOnly bool,
	collateralDenom string,
	collateralDelta uint64,
	sizeDeltaUSD uint64,
	triggerPrice uint64,
	acceptablePrice uint64,
) uint64 {
	runtime.AssertOriginCall()
	feeMode := types.FeeModeFlat
	if reduceOnly {
		feeMode = ""
	}
	return createOrderInternal(
		cur,
		marketID,
		side,
		orderType,
		reduceOnly,
		collateralDenom,
		collateralDelta,
		sizeDeltaUSD,
		triggerPrice,
		acceptablePrice,
		feeMode,
	)
}

func CreateOrderWithFeeMode(
	cur realm,
	marketID string,
	side string,
	orderType string,
	reduceOnly bool,
	collateralDenom string,
	collateralDelta uint64,
	sizeDeltaUSD uint64,
	triggerPrice uint64,
	acceptablePrice uint64,
	feeMode string,
) uint64 {
	runtime.AssertOriginCall()
	return createOrderInternal(
		cur,
		marketID,
		side,
		orderType,
		reduceOnly,
		collateralDenom,
		collateralDelta,
		sizeDeltaUSD,
		triggerPrice,
		acceptablePrice,
		feeMode,
	)
}

func createOrderInternal(
	cur realm,
	marketID string,
	side string,
	orderType string,
	reduceOnly bool,
	collateralDenom string,
	collateralDelta uint64,
	sizeDeltaUSD uint64,
	triggerPrice uint64,
	acceptablePrice uint64,
	feeMode string,
) uint64 {
	if paused {
		panic(ErrPaused)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	if (closeOnly || rec.cfg.ReduceOnly || lp_vault.IsCloseOnly()) && !reduceOnly {
		panic(ErrCloseOnly)
	}

	normSide := types.NormalizeSide(side)
	normType := types.NormalizeOrderType(orderType)
	if normSide == "" || normType == "" || sizeDeltaUSD == 0 || sizeDeltaUSD > ^uint64(0)/2 || acceptablePrice == 0 {
		panic(ErrInvalidOrder)
	}
	if normType != types.OrderMarket && triggerPrice == 0 {
		panic(ErrInvalidOrder)
	}

	trader := cur.Previous().Address()
	posKey := types.PositionKey(trader, marketID, normSide)

	var normDenom string
	var normFeeMode string
	if reduceOnly {
		pRaw := positions.Get(posKey)
		if pRaw == nil {
			panic(ErrPositionNotFound)
		}
		pos := pRaw.(*types.Position)
		if collateralDelta != 0 {
			panic(ErrInvalidOrder)
		}
		if strings.TrimSpace(collateralDenom) != "" {
			normDenom = types.NormalizeCollateral(collateralDenom)
			if normDenom != pos.CollateralDenom {
				panic(ErrInvalidOrder)
			}
		} else {
			normDenom = pos.CollateralDenom
		}
		posFee := types.EffectiveFeeMode(pos.FeeMode)
		if strings.TrimSpace(feeMode) == "" {
			normFeeMode = posFee
		} else {
			normFeeMode = types.NormalizeFeeMode(feeMode)
			if normFeeMode == "" || normFeeMode != posFee {
				panic(ErrInvalidOrder)
			}
		}
	} else {
		normDenom = types.NormalizeCollateral(collateralDenom)
		if normDenom == "" || collateralDelta == 0 || sizeDeltaUSD < rec.cfg.MinOrderSizeUSD {
			panic(ErrInvalidOrder)
		}
		if strings.TrimSpace(feeMode) == "" {
			normFeeMode = types.FeeModeFlat
		} else {
			normFeeMode = types.NormalizeFeeMode(feeMode)
			if normFeeMode == "" {
				panic(ErrInvalidOrder)
			}
		}
		if normFeeMode == types.FeeModePnLShare && rec.cfg.PnLShareBps == 0 {
			panic(ErrPnLShareDisabled)
		}
		if pRaw := positions.Get(posKey); pRaw != nil {
			pos := pRaw.(*types.Position)
			if pos.CollateralDenom != normDenom || types.EffectiveFeeMode(pos.FeeMode) != normFeeMode {
				panic(ErrInvalidOrder)
			}
		}
	}

	sentUgnot := unsafe.OriginSend().AmountOf("ugnot")
	if sentUgnot < 0 {
		panic(ErrInsufficientFee)
	}
	sentU64 := uint64(sentUgnot)

	var execFeeUgnot uint64
	if normDenom == types.CollateralUGNOT && collateralDelta > 0 {
		if sentU64 < collateralDelta || sentU64-collateralDelta < minExecFeeUgnot {
			panic(ErrInsufficientFee)
		}
		execFeeUgnot = sentU64 - collateralDelta
		sendUgnot(cur, vaultAddr, collateralDelta)
		lp_vault.RecordPendingUgnot(cross(cur), collateralDelta)
	} else {
		if sentU64 < minExecFeeUgnot {
			panic(ErrInsufficientFee)
		}
		execFeeUgnot = sentU64
		if collateralDelta > 0 {
			lp_vault.LockPendingAusdc(cross(cur), trader, collateralDelta)
		}
	}
	nextPendingFees, feeOk := addU64(pendingExecFeesUgnot, execFeeUgnot)
	if !feeOk {
		panic(ErrMathOverflow)
	}
	pendingExecFeesUgnot = nextPendingFees

	now := time.Now().Unix()
	height := runtime.ChainHeight()
	expireTime := now + rec.cfg.MaxSettleWindowSec
	if normType != types.OrderMarket {
		expireTime = 0 // GTC conditional orders until cancelled
	}

	nextOrderID++
	id := nextOrderID
	ord := &types.Order{
		OrderID:         id,
		Trader:          trader,
		MarketID:        marketID,
		Side:            normSide,
		OrderType:       normType,
		ReduceOnly:      reduceOnly,
		CollateralDenom: normDenom,
		CollateralDelta: collateralDelta,
		ExecFeeUgnot:    execFeeUgnot,
		SizeDeltaUSD:    sizeDeltaUSD,
		TriggerPrice:    triggerPrice,
		AcceptablePrice: acceptablePrice,
		FeeMode:         normFeeMode,
		CommitHeight:    height,
		CommitTime:      now,
		ExpireTime:      expireTime,
		Status:          types.StatusPending,
	}
	orders.Set(types.OrderKey(id), ord)

	chain.Emit(
		"OrderCreated",
		"order_id", strconv.FormatUint(id, 10),
		"trader", trader.String(),
		"market_id", marketID,
		"side", normSide,
		"order_type", normType,
		"reduce_only", strconv.FormatBool(reduceOnly),
		"collateral_denom", normDenom,
		"collateral_delta", strconv.FormatUint(collateralDelta, 10),
		"size_delta_usd", strconv.FormatUint(sizeDeltaUSD, 10),
		"fee_mode", normFeeMode,
		"commit_height", strconv.FormatInt(height, 10),
		"commit_time", strconv.FormatInt(now, 10),
	)
	return id
}

// CancelOrder cancels an order, strictly blocking MARKET cancels before MaxSettleWindowSec (anti-free-option).
func CancelOrder(cur realm, orderID uint64) {
	key := types.OrderKey(orderID)
	raw := orders.Get(key)
	if raw == nil {
		panic(ErrOrderNotFound)
	}
	ord := raw.(*types.Order)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if ord.OrderType == types.OrderMarket {
		if now <= ord.ExpireTime {
			panic(ErrFreeOptionCancel)
		}
	} else {
		isExpired := ord.ExpireTime > 0 && now > ord.ExpireTime
		orphanedReduce := ord.ReduceOnly && !positions.Has(types.PositionKey(ord.Trader, ord.MarketID, ord.Side))
		if caller != ord.Trader && !isExpired && !orphanedReduce {
			panic(ErrUnauthorized)
		}
	}

	orders.Remove(key)
	if ord.CollateralDelta > 0 {
		lp_vault.RefundPending(cross(cur), ord.Trader, ord.CollateralDenom, ord.CollateralDelta)
	}

	feeRecipient := caller
	if ord.OrderType == types.OrderMarket {
		rec, mOk := getMarket(ord.MarketID)
		if paused || lp_vault.IsPaused() || oracle_adapter.IsPaused() || (mOk && rec.cfg.Paused) {
			feeRecipient = ord.Trader
		}
	}
	if ord.ExecFeeUgnot > 0 {
		pendingExecFeesUgnot -= ord.ExecFeeUgnot
		sendUgnot(cur, feeRecipient, ord.ExecFeeUgnot)
	}

	chain.Emit("OrderCancelled", "order_id", strconv.FormatUint(orderID, 10), "reason", "cancelled", "by", caller.String())
}

func autoCancelOrder(cur realm, ord *types.Order, keeper address, reason string) {
	orders.Remove(types.OrderKey(ord.OrderID))
	if ord.CollateralDelta > 0 {
		lp_vault.RefundPending(cross(cur), ord.Trader, ord.CollateralDenom, ord.CollateralDelta)
	}
	if ord.ExecFeeUgnot > 0 {
		pendingExecFeesUgnot -= ord.ExecFeeUgnot
		sendUgnot(cur, keeper, ord.ExecFeeUgnot)
	}
	chain.Emit("OrderCancelled", "order_id", strconv.FormatUint(ord.OrderID, 10), "reason", reason, "by", keeper.String())
}

func marketNetSkew(longOI, shortOI uint64) uint64 {
	if longOI >= shortOI {
		return longOI - shortOI
	}
	return shortOI - longOI
}

func totalOIExposureAcrossMarkets() (grossOI, netOI uint64, ok bool) {
	for _, id := range marketIDs {
		rec, exists := getMarket(id)
		if !exists {
			continue
		}
		mktGross, ok1 := addU64(rec.state.LongSizeUSD, rec.state.ShortSizeUSD)
		if !ok1 {
			return 0, 0, false
		}
		grossOI, ok1 = addU64(grossOI, mktGross)
		if !ok1 {
			return 0, 0, false
		}
		netOI, ok1 = addU64(netOI, marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD))
		if !ok1 {
			return 0, 0, false
		}
	}
	return grossOI, netOI, true
}

func effectiveReservedOI(grossOI, netOI uint64) uint64 {
	halfGross := (grossOI / MaxGrossUtilizationFactor) + (grossOI % MaxGrossUtilizationFactor)
	return maxU64(netOI, halfGross)
}

func totalReservedAcrossMarkets() (uint64, bool) {
	grossOI, netOI, ok := totalOIExposureAcrossMarkets()
	if !ok {
		return 0, false
	}
	return effectiveReservedOI(grossOI, netOI), true
}

func conservativeOpenPoolEquityUSD(activeRec *marketRecord, activeMarkPrice uint64) uint64 {
	lpUSD, _ := fp.Tokens6ToUsd8(lp_vault.LPPoolAusdc())
	var netUPnL types_v2.I128
	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok || (rec.state.LongSizeUSD == 0 && rec.state.ShortSizeUSD == 0) {
			continue
		}
		var mark uint64
		if activeRec != nil && id == activeRec.cfg.MarketID {
			mark = activeMarkPrice
		} else if !rec.cfg.IsRatio() {
			if pd, pOk := oracle_adapter.ReadLatestBestEffort(rec.cfg.FeedID); pOk && pd.Price > 0 {
				mark = pd.Price
			}
		} else {
			basePD, bOk := oracle_adapter.ReadLatestBestEffort(rec.cfg.FeedID)
			quotePD, qOk := oracle_adapter.ReadLatestBestEffort(rec.cfg.QuoteFeedID)
			if bOk && qOk && basePD.Price > 0 && quotePD.Price > 0 {
				if rec.cfg.MaxLegSkewSec <= 0 || absDiffInt64(basePD.Timestamp, quotePD.Timestamp) <= rec.cfg.MaxLegSkewSec {
					if ratio, _, rOk := math.ComputeRatioPrice(basePD.Price, basePD.Timestamp, quotePD.Price, quotePD.Timestamp, rec.cfg.MaxLegSkewSec); rOk {
						mark = ratio
					}
				}
			}
		}
		if mark == 0 {
			continue
		}
		mktUPnL, mOk := math.MarketNetTraderUPnLUSD(rec.state, mark)
		if !mOk {
			continue
		}
		if next, aOk := netUPnL.Add(mktUPnL); aOk {
			netUPnL = next
		}
	}
	if netUPnL.IsPos() {
		return lp_vault.PoolEquityUSD(netUPnL)
	}
	return lpUSD
}

func utilizationExceeded(poolEqUSD, maxUtilBps, nextGrossOI, nextNetOI uint64) bool {
	rhsNet := types_v2.Mul64(poolEqUSD, maxUtilBps)
	if types_v2.Mul64(nextNetOI, fp.BpsScale).Cmp(rhsNet) > 0 {
		return true
	}
	if maxUtilBps > (^uint64(0))/MaxGrossUtilizationFactor {
		return false
	}
	rhsGross := types_v2.Mul64(poolEqUSD, maxUtilBps*MaxGrossUtilizationFactor)
	return types_v2.Mul64(nextGrossOI, fp.BpsScale).Cmp(rhsGross) > 0
}

func sizeToBase(isLong bool, sizeUSD, execPrice uint64) (uint64, bool) {
	if isLong {
		return fp.MulDiv64Floor(sizeUSD, fp.PriceScale, execPrice)
	}
	return fp.MulDiv64Ceil(sizeUSD, fp.PriceScale, execPrice)
}

func sliceCloseBase(isLong bool, sizeBase, closeUSD, sizeUSD uint64) (uint64, bool) {
	if isLong {
		return fp.MulDiv64Floor(sizeBase, closeUSD, sizeUSD)
	}
	return fp.MulDiv64Ceil(sizeBase, closeUSD, sizeUSD)
}

func checkTriggerCondition(ord *types.Order, markPrice uint64) bool {
	switch ord.OrderType {
	case types.OrderMarket:
		return true
	case types.OrderLimit:
		isBuy := (ord.Side == types.SideLong) != ord.ReduceOnly
		if isBuy {
			return markPrice <= ord.TriggerPrice
		}
		return markPrice >= ord.TriggerPrice
	case types.OrderTakeProfit:
		if ord.Side == types.SideLong {
			return markPrice >= ord.TriggerPrice
		}
		return markPrice <= ord.TriggerPrice
	case types.OrderStopLoss:
		if ord.Side == types.SideLong {
			return markPrice <= ord.TriggerPrice
		}
		return markPrice >= ord.TriggerPrice
	default:
		return false
	}
}

type closeSlice struct {
	closeUSD        uint64
	closeBase       uint64
	marginToRelease uint64
	remColl         uint64
	remSize         uint64
	remBase         uint64
	isFullClose     bool
}

func computeCloseSlice(
	pos *types.Position,
	reqUSD uint64,
	state types.MarketState,
	cfg types.MarketConfig,
	markPrice uint64,
	gnotPriceUSD uint64,
	ugnotFactorBps uint64,
) closeSlice {
	fullClose := closeSlice{
		closeUSD:        pos.SizeUSD,
		closeBase:       pos.SizeBase,
		marginToRelease: pos.CollateralAmt,
		isFullClose:     true,
	}
	if reqUSD >= pos.SizeUSD {
		return fullClose
	}
	closeUSD := reqUSD
	closeBase, ok := sliceCloseBase(pos.Side == types.SideLong, pos.SizeBase, closeUSD, pos.SizeUSD)
	if !ok || closeBase == 0 || closeBase >= pos.SizeBase {
		return fullClose
	}
	marginToRelease, ok := fp.MulDiv64Floor(pos.CollateralAmt, closeUSD, pos.SizeUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	remColl := pos.CollateralAmt - marginToRelease
	remSize := pos.SizeUSD - closeUSD
	remBase := pos.SizeBase - closeBase
	if remColl == 0 || remSize < cfg.MinOrderSizeUSD {
		return fullClose
	}
	remCollUSD, ok1 := math.CollateralValueUSD(pos.CollateralDenom, remColl, gnotPriceUSD, ugnotFactorBps)
	remInit, ok2 := fp.MulDiv64Ceil(remSize, fp.BpsScale, cfg.MaxLeverageBps)
	if !ok1 || !ok2 || remCollUSD < remInit {
		return fullClose
	}
	remPos := *pos
	remPos.CollateralAmt = remColl
	remPos.SizeUSD = remSize
	remPos.SizeBase = remBase
	remEval, evalOk := math.EvaluatePosition(remPos, state, cfg, markPrice, gnotPriceUSD, ugnotFactorBps)
	if !evalOk || remEval.Liquidatable || remEval.SoftLiquidatable {
		return fullClose
	}
	return closeSlice{
		closeUSD:        closeUSD,
		closeBase:       closeBase,
		marginToRelease: marginToRelease,
		remColl:         remColl,
		remSize:         remSize,
		remBase:         remBase,
		isFullClose:     false,
	}
}

func computeSliceAccrual(rec *marketRecord, pos *types.Position, sizeUSD, sizeBase uint64) (types_v2.I128, uint64, bool) {
	if pos.Side == types.SideLong {
		fundOwed, ok := math.FundingOwedUSD(sizeBase, rec.state.CumFundingLong, pos.EntryFundingCum)
		if !ok {
			return types_v2.I128Zero(), 0, false
		}
		borrowOwed, ok := math.BorrowOwedUSD(sizeUSD, rec.state.CumBorrowLong, pos.EntryBorrowCum)
		if !ok {
			return types_v2.I128Zero(), 0, false
		}
		return fundOwed, borrowOwed, true
	}
	fundOwed, ok := math.FundingOwedUSD(sizeBase, rec.state.CumFundingShort, pos.EntryFundingCum)
	if !ok {
		return types_v2.I128Zero(), 0, false
	}
	borrowOwed, ok := math.BorrowOwedUSD(sizeUSD, rec.state.CumBorrowShort, pos.EntryBorrowCum)
	if !ok {
		return types_v2.I128Zero(), 0, false
	}
	return fundOwed, borrowOwed, true
}

func computePositionAccrual(rec *marketRecord, pos *types.Position) (types_v2.I128, uint64, bool) {
	return computeSliceAccrual(rec, pos, pos.SizeUSD, pos.SizeBase)
}

type batchExecOverride struct {
	active            bool
	execPrice         uint64
	sideTotalUSD      uint64
	matchedUSD        uint64
	cowFeeDiscountBps uint64
	feeCapActive      bool
	feeSideTotalUSD   uint64
	feeMatchedUSD     uint64
	feeOrderCapUSD    uint64
}

func settleOrderWithPrices(
	cur realm,
	ord *types.Order,
	keeper address,
	feedPD types_v2.PriceData,
	gnotPriceUSD uint64,
	now int64,
	height int64,
) bool {
	ok, _ := settleOrderWithOverride(cur, ord, keeper, feedPD, gnotPriceUSD, now, height, batchExecOverride{}, true)
	return ok
}

func settleOrderWithOverride(
	cur realm,
	ord *types.Order,
	keeper address,
	feedPD types_v2.PriceData,
	gnotPriceUSD uint64,
	now int64,
	height int64,
	ov batchExecOverride,
	panicOnCondErr bool,
) (bool, uint64) {
	rec, ok := getMarket(ord.MarketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if paused || rec.cfg.Paused {
		if !panicOnCondErr && ord.OrderType != types.OrderMarket {
			return false, 0
		}
		panic(ErrPaused)
	}

	if ord.OrderType == types.OrderMarket {
		if height < ord.CommitHeight+rec.cfg.MinDelayBlocks {
			panic(ErrTooEarly)
		}
		if now > ord.ExpireTime {
			panic(ErrOrderExpired)
		}
		if feedPD.Timestamp <= ord.CommitTime {
			panic(ErrTooEarly)
		}
		if rec.cfg.MaxTickOffsetSec > 0 && feedPD.Timestamp > ord.CommitTime+rec.cfg.MaxTickOffsetSec {
			panic(ErrOrderExpired)
		}
	} else {
		if height < ord.CommitHeight+rec.cfg.MinDelayBlocks {
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrTooEarly)
		}
		if ord.ExpireTime > 0 && now > ord.ExpireTime {
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrOrderExpired)
		}
		if feedPD.Timestamp <= ord.CommitTime {
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrTooEarly)
		}
		if !checkTriggerCondition(ord, feedPD.Price) {
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrTriggerNotMet)
		}
	}

	accrueMarketWithMark(rec, feedPD.Price, now)
	liveLong, liveShort := math.MarketLiveOI(rec.state, feedPD.Price)
	posKey := types.PositionKey(ord.Trader, ord.MarketID, ord.Side)
	isLong := ord.Side == types.SideLong

	if !ord.ReduceOnly {
		if closeOnly || rec.cfg.ReduceOnly || lp_vault.IsCloseOnly() {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "close_only")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrCloseOnly)
		}

		var execPrice uint64
		if ov.active {
			execPrice = ov.execPrice
		} else {
			execPrice, _, ok = math.ExecutionPrice(
				feedPD.Price,
				liveLong,
				liveShort,
				ord.SizeDeltaUSD,
				isLong,
				true,
				rec.cfg.SkewScaleUSD,
			)
			if !ok {
				execPrice = 0
			}
		}
		if execPrice == 0 {
			panic(ErrMathOverflow)
		}

		// Directional slippage protection
		if (isLong && execPrice > ord.AcceptablePrice) || (!isLong && execPrice < ord.AcceptablePrice) {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "slippage")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrSlippage)
		}

		// OI cap check (overflow-checked on active side only)
		candLong := rec.state.LongSizeUSD
		candShort := rec.state.ShortSizeUSD
		if isLong {
			nextLongOI, longOk := addU64(rec.state.LongSizeUSD, ord.SizeDeltaUSD)
			if !longOk || (rec.cfg.MaxLongOIUSD > 0 && nextLongOI > rec.cfg.MaxLongOIUSD) {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "max_oi")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrOICapExceeded)
			}
			candLong = nextLongOI
		} else {
			nextShortOI, shortOk := addU64(rec.state.ShortSizeUSD, ord.SizeDeltaUSD)
			if !shortOk || (rec.cfg.MaxShortOIUSD > 0 && nextShortOI > rec.cfg.MaxShortOIUSD) {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "max_oi")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrOICapExceeded)
			}
			candShort = nextShortOI
		}

		// Pool utilization check (enforces net skew <= maxUtilBps and gross OI <= 2x maxUtilBps against pool equity net of positive uPnL)
		poolEqUSD := conservativeOpenPoolEquityUSD(rec, feedPD.Price)
		curGrossOI, curNetOI, curResOk := totalOIExposureAcrossMarkets()
		if !curResOk {
			panic(ErrMathOverflow)
		}
		curMktSkew := marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD)
		nextMktSkew := marketNetSkew(candLong, candShort)
		nextGrossOI, resOk := addU64(curGrossOI, ord.SizeDeltaUSD)
		var nextNetOI uint64
		var netOk bool
		if resOk && curNetOI >= curMktSkew {
			nextNetOI, netOk = addU64(curNetOI-curMktSkew, nextMktSkew)
		}
		if !resOk || !netOk || utilizationExceeded(poolEqUSD, lp_vault.MaxUtilizationBps(), nextGrossOI, nextNetOI) {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "max_utilization")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrUtilCapExceeded)
		}

		curTotalUgnotOI, ugnotOk := totalUgnotGrossOI()
		if !ugnotOk {
			panic(ErrMathOverflow)
		}
		if ugnotOpenCapExceeded(rec.cfg, rec.state.LongUgnotSizeUSD, rec.state.ShortUgnotSizeUSD, curTotalUgnotOI, poolEqUSD, isLong, ord.CollateralDenom, ord.SizeDeltaUSD) {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "ugnot_oi_cap")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrUgnotOICapExceeded)
		}

		// Compute base delta & open fee (with PNL_SHARE zero-upfront or CoW batch discount)
		ordFeeMode := types.EffectiveFeeMode(ord.FeeMode)
		var existingPos *types.Position
		if pRaw := positions.Get(posKey); pRaw != nil {
			existingPos = pRaw.(*types.Position)
			if existingPos.CollateralDenom != ord.CollateralDenom {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "collateral_denom_mismatch")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrInvalidOrder)
			}
			if types.EffectiveFeeMode(existingPos.FeeMode) != ordFeeMode {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "fee_mode_mismatch")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrInvalidOrder)
			}
		}
		if ordFeeMode == types.FeeModePnLShare {
			if rec.cfg.PnLShareBps == 0 {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "pnl_share_disabled")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrPnLShareDisabled)
			}
			if pnlShareSkewCapExceeded(rec.cfg, rec.state.LongSizeUSD, rec.state.ShortSizeUSD, isLong, ord.SizeDeltaUSD) {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "pnl_share_skew_cap")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrPnLShareDisabled)
			}
		}

		deltaBase, ok := sizeToBase(isLong, ord.SizeDeltaUSD, execPrice)
		if !ok || deltaBase == 0 {
			panic(ErrMathOverflow)
		}
		if isLong {
			if _, bOk := addU64(rec.state.LongSizeBase, deltaBase); !bOk {
				panic(ErrMathOverflow)
			}
		} else {
			if _, bOk := addU64(rec.state.ShortSizeBase, deltaBase); !bOk {
				panic(ErrMathOverflow)
			}
		}
		rawOpenFeeUSD, baseFeeUSD, cowMatchedUSD, ok := computeOpenFee(rec, ordFeeMode, ord.SizeDeltaUSD, ov)
		if !ok {
			panic(ErrMathOverflow)
		}
		skewMatchedUSD := maxU64(cowMatchedUSD, rawBatchMatchedPortion(ord.SizeDeltaUSD, ov))
		skewRes, sOk := applySkewFeeAdjustment(
			rec.cfg,
			ordFeeMode,
			ord.SizeDeltaUSD,
			ord.SizeDeltaUSD,
			liveLong,
			liveShort,
			isLong,
			ov.active,
			rawOpenFeeUSD,
			baseFeeUSD,
			skewMatchedUSD,
		)
		if !sOk {
			panic(ErrMathOverflow)
		}
		openFeeUSD := skewRes.feeUSD
		feeSavedUSD := skewRes.cowFeeSavedUSD
		fullCounterSkew := isFullCounterSkewOpen(ordFeeMode, ord.SizeDeltaUSD, skewRes.reducingUSD, skewMatchedUSD, ov.active)
		skewEligible := fullCounterSkew
		if existingPos != nil {
			skewEligible = existingPos.SkewRebateEligible && fullCounterSkew
		}

		var accruedDebtUSD uint64
		var fundingOwedUSD uint64
		var fundingCreditUSD uint64

		if existingPos != nil {
			fundOwed, borrowOwed, aOk := computePositionAccrual(rec, existingPos)
			if !aOk {
				panic(ErrMathOverflow)
			}
			accruedDebtUSD = borrowOwed
			if fundOwed.IsPos() {
				if fundOwed.Mag.Hi != 0 {
					panic(ErrMathOverflow)
				}
				fundingOwedUSD = fundOwed.Mag.Lo
				var dOk bool
				accruedDebtUSD, dOk = addU64(accruedDebtUSD, fundingOwedUSD)
				if !dOk {
					panic(ErrMathOverflow)
				}
			} else if fundOwed.IsNeg() {
				if fundOwed.Mag.Hi != 0 {
					panic(ErrMathOverflow)
				}
				fundingCreditUSD = fundOwed.Mag.Lo
			}
		}

		if fundingCreditUSD > 0 && !ov.active {
			adjPoolEq := subSat64(poolEqUSD, fundingCreditUSD)
			if utilizationExceeded(adjPoolEq, lp_vault.MaxUtilizationBps(), nextGrossOI, nextNetOI) {
				if ord.OrderType == types.OrderMarket {
					autoCancelOrder(cur, ord, keeper, "max_utilization")
					return false, 0
				}
				if !panicOnCondErr {
					return false, 0
				}
				panic(ErrUtilCapExceeded)
			}
		}

		totalFeeUSD, tfOk := addU64(openFeeUSD, accruedDebtUSD)
		if !tfOk {
			panic(ErrMathOverflow)
		}
		feeTokens, ok := math.UsdToCollateralCeil(ord.CollateralDenom, totalFeeUSD, gnotPriceUSD)
		if !ok {
			panic(ErrMathOverflow)
		}
		var fundingFeeTokens uint64
		if fundingOwedUSD > 0 {
			ft, ftOk := math.UsdToCollateralCeil(ord.CollateralDenom, fundingOwedUSD, gnotPriceUSD)
			if !ftOk {
				panic(ErrMathOverflow)
			}
			if ft > feeTokens {
				ft = feeTokens
			}
			fundingFeeTokens = ft
		}

		var prevColl uint64
		if existingPos != nil {
			prevColl = existingPos.CollateralAmt
		}
		grossColl, gcOk := addU64(prevColl, ord.CollateralDelta)
		if !gcOk {
			panic(ErrMathOverflow)
		}
		if grossColl <= feeTokens {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "insufficient_margin")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrLeverageExceeded)
		}
		newColl := grossColl - feeTokens

		var newSizeUSD, newSizeBase uint64
		if existingPos != nil {
			var szOk, bOk bool
			newSizeUSD, szOk = addU64(existingPos.SizeUSD, ord.SizeDeltaUSD)
			newSizeBase, bOk = addU64(existingPos.SizeBase, deltaBase)
			if !szOk || !bOk {
				panic(ErrMathOverflow)
			}
		} else {
			newSizeUSD = ord.SizeDeltaUSD
			newSizeBase = deltaBase
		}
		newEntryPrice, ok := fp.MulDiv64Floor(newSizeUSD, fp.PriceScale, newSizeBase)
		if !ok || newEntryPrice == 0 {
			panic(ErrMathOverflow)
		}
		newEntryOraclePrice := feedPD.Price
		if existingPos != nil {
			prevOracle := existingPos.EntryOraclePrice
			if prevOracle == 0 {
				prevOracle = existingPos.EntryPrice
			}
			t1 := types_v2.Mul64(existingPos.SizeUSD, prevOracle)
			t2 := types_v2.Mul64(ord.SizeDeltaUSD, feedPD.Price)
			sum, ovSum := t1.Add(t2)
			if !ovSum {
				var avg types_v2.U128
				var avgOk bool
				if isLong {
					avg, avgOk = fp.MulDivU128x64Floor(sum, 1, newSizeUSD)
				} else {
					avg, avgOk = fp.MulDivU128x64Ceil(sum, 1, newSizeUSD)
				}
				if avgOk && avg.Hi == 0 && avg.Lo > 0 {
					newEntryOraclePrice = avg.Lo
				}
			} else if (isLong && prevOracle < newEntryOraclePrice) || (!isLong && prevOracle > newEntryOraclePrice) {
				newEntryOraclePrice = prevOracle
			}
		}

		// Leverage & post-open health check
		collUSD, ok := math.CollateralValueUSD(ord.CollateralDenom, newColl, gnotPriceUSD, lp_vault.UgnotFactorBps())
		if !ok {
			panic(ErrMathOverflow)
		}
		initMargin, ok := fp.MulDiv64Ceil(newSizeUSD, fp.BpsScale, rec.cfg.MaxLeverageBps)
		if !ok {
			panic(ErrMathOverflow)
		}
		if collUSD < initMargin {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "max_leverage")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrLeverageExceeded)
		}

		var posShareBps uint64
		if ordFeeMode == types.FeeModePnLShare {
			posShareBps = effectiveLockedPnLShareBps(existingPos, rec.cfg.PnLShareBps)
		}
		var prevOpenFees, prevMakerRebates uint64
		if existingPos != nil {
			prevOpenFees = existingPos.OpenFeesPaidUSD
			prevMakerRebates = existingPos.MakerRebatesUSD
		}

		openedAt := now
		if existingPos != nil && existingPos.OpenedAtTime > 0 && existingPos.OpenedAtTime < now {
			tOld := types_v2.Mul64(existingPos.SizeUSD, uint64(existingPos.OpenedAtTime))
			tNew := types_v2.Mul64(ord.SizeDeltaUSD, uint64(now))
			if sumT, ovT := tOld.Add(tNew); !ovT {
				if avgT, tOk := fp.MulDivU128x64Floor(sumT, 1, newSizeUSD); tOk && avgT.Hi == 0 && avgT.Lo > 0 {
					openedAt = int64(avgT.Lo)
				}
			}
		}

		var candidatePos types.Position
		if isLong {
			candidatePos = types.Position{
				Trader:             ord.Trader,
				MarketID:           ord.MarketID,
				Side:               ord.Side,
				CollateralDenom:    ord.CollateralDenom,
				CollateralAmt:      newColl,
				SizeUSD:            newSizeUSD,
				SizeBase:           newSizeBase,
				EntryPrice:         newEntryPrice,
				EntryOraclePrice:   newEntryOraclePrice,
				EntryFundingCum:    rec.state.CumFundingLong,
				EntryBorrowCum:     rec.state.CumBorrowLong,
				FeeMode:            ordFeeMode,
				PnLShareBps:        posShareBps,
				OpenedAtTime:       openedAt,
				SkewRebateEligible: skewEligible,
				OpenFeesPaidUSD:    satAdd64(prevOpenFees, openFeeUSD),
				MakerRebatesUSD:    prevMakerRebates,
				LastUpdatedTime:    now,
				LastUpdatedBlock:   height,
			}
		} else {
			candidatePos = types.Position{
				Trader:             ord.Trader,
				MarketID:           ord.MarketID,
				Side:               ord.Side,
				CollateralDenom:    ord.CollateralDenom,
				CollateralAmt:      newColl,
				SizeUSD:            newSizeUSD,
				SizeBase:           newSizeBase,
				EntryPrice:         newEntryPrice,
				EntryOraclePrice:   newEntryOraclePrice,
				EntryFundingCum:    rec.state.CumFundingShort,
				EntryBorrowCum:     rec.state.CumBorrowShort,
				FeeMode:            ordFeeMode,
				PnLShareBps:        posShareBps,
				OpenedAtTime:       openedAt,
				SkewRebateEligible: skewEligible,
				OpenFeesPaidUSD:    satAdd64(prevOpenFees, openFeeUSD),
				MakerRebatesUSD:    prevMakerRebates,
				LastUpdatedTime:    now,
				LastUpdatedBlock:   height,
			}
		}
		eval, ok := math.EvaluatePosition(candidatePos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, lp_vault.UgnotFactorBps())
		if !ok || eval.Liquidatable || eval.SoftLiquidatable {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "unhealthy_post_open")
				return false, 0
			}
			if !panicOnCondErr {
				return false, 0
			}
			panic(ErrLeverageExceeded)
		}

		// Commit vault & state updates
		lp_vault.PromotePendingToMargin(cross(cur), ord.CollateralDenom, ord.CollateralDelta)
		if feeTokens > 0 {
			splitTokens := feeTokens - fundingFeeTokens
			if ord.CollateralDenom == types.CollateralAUSDC {
				if splitTokens > 0 {
					lp_vault.ChargeFeeAusdc(cross(cur), true, splitTokens)
				}
				if fundingFeeTokens > 0 {
					lp_vault.ChargeFundingAusdc(cross(cur), fundingFeeTokens)
					divertCollectedFunding(cur, rec.cfg, liveLong, liveShort, ord.CollateralDenom, 0, types_v2.I128FromUint64(fundingOwedUSD))
				}
			} else {
				if splitTokens > 0 {
					lp_vault.ChargeFeeUgnot(cross(cur), splitTokens)
				}
				if fundingFeeTokens > 0 {
					lp_vault.ChargeFundingUgnot(cross(cur), fundingFeeTokens)
				}
			}
		}
		if fundingCreditUSD > 0 {
			// Pay positive funding credit earned by existing position prior to merge.
			if ord.CollateralDenom == types.CollateralUGNOT {
				lp_vault.SettlePnLUgnot(cross(cur), ord.Trader, 0, types_v2.I128FromUint64(fundingCreditUSD), gnotPriceUSD, false, 0, "")
			} else {
				lp_vault.SettlePnLAusdc(cross(cur), ord.Trader, 0, types_v2.I128FromUint64(fundingCreditUSD), false, 0, "")
			}
		}
		paidMakerRebateUSD := payRebateAusdc(cur, ord.Trader, skewRes.makerRebateUSD)
		candidatePos.MakerRebatesUSD = satAdd64(candidatePos.MakerRebatesUSD, paidMakerRebateUSD)
		rec.state.TotalSkewFeeWaivedUSD = satAdd64(rec.state.TotalSkewFeeWaivedUSD, skewRes.skewFeeWaivedUSD)
		rec.state.TotalMakerRebatesUSD = satAdd64(rec.state.TotalMakerRebatesUSD, paidMakerRebateUSD)

		positions.Set(posKey, &candidatePos)
		addMarketOI(rec, isLong, ord.CollateralDenom, ord.SizeDeltaUSD, deltaBase)

		orders.Remove(types.OrderKey(ord.OrderID))
		pushTrade(types.TradeRecord{
			OrderID:       ord.OrderID,
			Trader:        ord.Trader,
			MarketID:      ord.MarketID,
			Side:          ord.Side,
			OrderType:     ord.OrderType,
			ReduceOnly:    false,
			SizeUSD:       ord.SizeDeltaUSD,
			ExecPrice:     execPrice,
			FeeUSD:        openFeeUSD,
			CowMatchedUSD: cowMatchedUSD,
			RebateUSD:     paidMakerRebateUSD,
			FeeMode:       ordFeeMode,
			RealizedPnL:   types_v2.I128Zero(),
			Timestamp:     now,
			BlockHeight:   height,
		})
		if ord.ExecFeeUgnot > 0 {
			pendingExecFeesUgnot -= ord.ExecFeeUgnot
			sendUgnot(cur, keeper, ord.ExecFeeUgnot)
		}
		clearingMode := "single"
		if ov.active {
			if cowMatchedUSD > 0 {
				clearingMode = "cow_batch"
			} else {
				clearingMode = "uniform_batch"
			}
		}
		chain.Emit(
			"OrderExecuted",
			"order_id", strconv.FormatUint(ord.OrderID, 10),
			"trader", ord.Trader.String(),
			"market_id", ord.MarketID,
			"side", ord.Side,
			"reduce_only", "false",
			"size_usd", strconv.FormatUint(ord.SizeDeltaUSD, 10),
			"exec_price", strconv.FormatUint(execPrice, 10),
			"fee_usd", strconv.FormatUint(openFeeUSD, 10),
			"cow_matched_usd", strconv.FormatUint(cowMatchedUSD, 10),
			"rebate_usd", strconv.FormatUint(paidMakerRebateUSD, 10),
			"fee_mode", ordFeeMode,
			"clearing_mode", clearingMode,
			"realized_pnl", "0",
		)
		chain.Emit("PositionUpdated", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "size_usd", strconv.FormatUint(newSizeUSD, 10))
		return true, feeSavedUSD
	}

	// --- ReduceOnly / Close Flow ---
	pRaw := positions.Get(posKey)
	if pRaw == nil {
		autoCancelOrder(cur, ord, keeper, "position_missing")
		return false, 0
	}
	pos := pRaw.(*types.Position)
	if pos.CollateralDenom != ord.CollateralDenom {
		autoCancelOrder(cur, ord, keeper, "collateral_denom_mismatch")
		return false, 0
	}
	cs := computeCloseSlice(pos, ord.SizeDeltaUSD, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, lp_vault.UgnotFactorBps())

	var execPrice uint64
	if ov.active {
		execPrice = ov.execPrice
	} else {
		execPrice, _, ok = math.ExecutionPrice(
			feedPD.Price,
			rec.state.LongSizeUSD,
			rec.state.ShortSizeUSD,
			cs.closeUSD,
			isLong,
			false,
			rec.cfg.SkewScaleUSD,
		)
		if !ok {
			execPrice = 0
		}
	}
	if execPrice == 0 {
		panic(ErrMathOverflow)
	}

	// Directional slippage on close: closing LONG is selling (>= acceptable), closing SHORT is buying (<= acceptable)
	if (isLong && execPrice < ord.AcceptablePrice) || (!isLong && execPrice > ord.AcceptablePrice) {
		if ord.OrderType == types.OrderMarket {
			autoCancelOrder(cur, ord, keeper, "slippage")
			return false, 0
		}
		if !panicOnCondErr {
			return false, 0
		}
		panic(ErrSlippage)
	}

	grossPnL, ok := math.PositionPnLUSD(pos.Side, cs.closeUSD, cs.closeBase, execPrice)
	if !ok {
		panic(ErrMathOverflow)
	}
	fundOwed, borrowOwed, aOk := computeSliceAccrual(rec, pos, cs.closeUSD, cs.closeBase)
	if !aOk {
		panic(ErrMathOverflow)
	}

	closeNotional, ok := fp.MulDiv64Ceil(cs.closeBase, execPrice, fp.PriceScale)
	if !ok {
		panic(ErrMathOverflow)
	}
	pnlExclFee, ok := grossPnL.Sub(fundOwed)
	if !ok {
		panic(ErrMathOverflow)
	}
	preFeePnL, ok := pnlExclFee.Sub(types_v2.I128FromUint64(borrowOwed))
	if !ok {
		panic(ErrMathOverflow)
	}

	posFeeMode := types.EffectiveFeeMode(pos.FeeMode)
	wasEligible := pos.SkewRebateEligible
	openedAt := pos.OpenedAtTime
	entryOracle := pos.EntryOraclePrice
	if entryOracle == 0 {
		entryOracle = pos.EntryPrice
	}
	rawCloseFeeUSD, baseCloseFeeUSD, cowMatchedUSD, ok := computeCloseFee(rec, pos, closeNotional, cs.closeUSD, preFeePnL, now, ov)
	if !ok {
		panic(ErrMathOverflow)
	}
	closeFeeUSD := rawCloseFeeUSD
	var feeSavedUSD uint64
	if baseCloseFeeUSD > rawCloseFeeUSD {
		feeSavedUSD = baseCloseFeeUSD - rawCloseFeeUSD
	}

	totalCloseFeeUSD, tfOk := addU64(borrowOwed, closeFeeUSD)
	if !tfOk {
		panic(ErrMathOverflow)
	}
	netPnL, ok := preFeePnL.Sub(types_v2.I128FromUint64(closeFeeUSD))
	if !ok {
		panic(ErrMathOverflow)
	}

	sliceOpenFeesPaid := pos.OpenFeesPaidUSD
	sliceMakerRebates := pos.MakerRebatesUSD
	if !cs.isFullClose {
		if pos.SizeUSD > 0 {
			if f, fOk := fp.MulDiv64Floor(pos.OpenFeesPaidUSD, cs.closeUSD, pos.SizeUSD); fOk {
				sliceOpenFeesPaid = minU64(f, pos.OpenFeesPaidUSD)
			} else {
				sliceOpenFeesPaid = 0
			}
			if r, rOk := fp.MulDiv64Ceil(pos.MakerRebatesUSD, cs.closeUSD, pos.SizeUSD); rOk {
				sliceMakerRebates = minU64(r, pos.MakerRebatesUSD)
			} else {
				sliceMakerRebates = pos.MakerRebatesUSD
			}
		}
		pos.OpenFeesPaidUSD -= sliceOpenFeesPaid
		pos.MakerRebatesUSD -= sliceMakerRebates
		pos.CollateralAmt = cs.remColl
		pos.SizeUSD = cs.remSize
		pos.SizeBase = cs.remBase
		pos.LastUpdatedTime = now
		pos.LastUpdatedBlock = height
	}

	var badDebt uint64
	if pos.CollateralDenom == types.CollateralAUSDC {
		badDebt, _ = lp_vault.SettlePnLAusdcWithFee(cross(cur), pos.Trader, cs.marginToRelease, pnlExclFee, totalCloseFeeUSD, false, 0, "")
	} else {
		_, badDebt, _ = lp_vault.SettlePnLUgnotWithFee(cross(cur), pos.Trader, cs.marginToRelease, pnlExclFee, totalCloseFeeUSD, gnotPriceUSD, false, 0, "")
	}
	divertCollectedFunding(cur, rec.cfg, rec.state.LongSizeUSD, rec.state.ShortSizeUSD, pos.CollateralDenom, badDebt, fundOwed)

	paidMakerRebateUSD := uint64(0)
	grossFeesPaid := satAdd64(sliceOpenFeesPaid, closeFeeUSD)
	netFeesPaid := subSat64(grossFeesPaid, sliceMakerRebates)
	var paidLossRebateUSD uint64
	if wasEligible && badDebt == 0 && cowMatchedUSD == 0 && (!ov.active || ov.matchedUSD == 0) && netPnL.IsNeg() && rec.cfg.LossRebateBps > 0 && posFeeMode == types.FeeModeFlat {
		var heldSec int64
		if now > openedAt {
			heldSec = now - openedAt
		}
		var adverseOracleLossUSD uint64
		if isLong && feedPD.Price < entryOracle {
			if loss, lOk := fp.MulDiv64Floor(cs.closeBase, entryOracle-feedPD.Price, fp.PriceScale); lOk {
				adverseOracleLossUSD = loss
			}
		} else if !isLong && feedPD.Price > entryOracle {
			if loss, lOk := fp.MulDiv64Floor(cs.closeBase, feedPD.Price-entryOracle, fp.PriceScale); lOk {
				adverseOracleLossUSD = loss
			}
		}
		if adverseOracleLossUSD > 0 {
			cappedLoss := adverseOracleLossUSD
			if netPnL.Mag.Hi == 0 && netPnL.Mag.Lo < cappedLoss {
				cappedLoss = netPnL.Mag.Lo
			}
			eligiblePnL := types_v2.I128FromUint64(cappedLoss).Negate()
			spotCollUSD, cOk := math.CollateralSpotValueUSD(pos.CollateralDenom, cs.marginToRelease, gnotPriceUSD)
			if cOk && spotCollUSD > 0 {
				lossRebateUSD := math.ComputeLossRebateUSD(eligiblePnL, spotCollUSD, rec.cfg.LossRebateBps, heldSec, rec.cfg.LossRebateMinHoldSec, true)
				if lossRebateUSD > netFeesPaid {
					lossRebateUSD = netFeesPaid
				}
				paidLossRebateUSD = payRebateAusdc(cur, pos.Trader, lossRebateUSD)
			}
		}
	}
	totalRebateUSD := satAdd64(paidMakerRebateUSD, paidLossRebateUSD)
	rec.state.TotalLossRebatesUSD = satAdd64(rec.state.TotalLossRebatesUSD, paidLossRebateUSD)

	if posFeeMode == types.FeeModePnLShare && closeFeeUSD > 0 {
		rec.state.TotalPnLShareFeesUSD = satAdd64(rec.state.TotalPnLShareFeesUSD, closeFeeUSD)
	}

	subMarketOI(rec, isLong, pos.CollateralDenom, cs.closeUSD, cs.closeBase)

	if cs.isFullClose {
		positions.Remove(posKey)
		chain.Emit("PositionClosed", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "realized_pnl", netPnL.String())
	} else {
		chain.Emit("PositionUpdated", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "size_usd", strconv.FormatUint(pos.SizeUSD, 10))
	}

	orders.Remove(types.OrderKey(ord.OrderID))
	pushTrade(types.TradeRecord{
		OrderID:       ord.OrderID,
		Trader:        ord.Trader,
		MarketID:      ord.MarketID,
		Side:          ord.Side,
		OrderType:     ord.OrderType,
		ReduceOnly:    true,
		SizeUSD:       cs.closeUSD,
		ExecPrice:     execPrice,
		FeeUSD:        closeFeeUSD,
		CowMatchedUSD: cowMatchedUSD,
		RebateUSD:     totalRebateUSD,
		FeeMode:       posFeeMode,
		RealizedPnL:   netPnL,
		Timestamp:     now,
		BlockHeight:   height,
	})
	if ord.ExecFeeUgnot > 0 {
		pendingExecFeesUgnot -= ord.ExecFeeUgnot
		sendUgnot(cur, keeper, ord.ExecFeeUgnot)
	}
	clearingMode := "single"
	if ov.active {
		if cowMatchedUSD > 0 {
			clearingMode = "cow_batch"
		} else {
			clearingMode = "uniform_batch"
		}
	}
	chain.Emit(
		"OrderExecuted",
		"order_id", strconv.FormatUint(ord.OrderID, 10),
		"trader", ord.Trader.String(),
		"market_id", ord.MarketID,
		"side", ord.Side,
		"reduce_only", "true",
		"size_usd", strconv.FormatUint(cs.closeUSD, 10),
		"exec_price", strconv.FormatUint(execPrice, 10),
		"fee_usd", strconv.FormatUint(closeFeeUSD, 10),
		"cow_matched_usd", strconv.FormatUint(cowMatchedUSD, 10),
		"rebate_usd", strconv.FormatUint(totalRebateUSD, 10),
		"fee_mode", posFeeMode,
		"clearing_mode", clearingMode,
		"realized_pnl", netPnL.String(),
	)
	return true, feeSavedUSD
}

func fetchPricesForOrder(cur realm, rec *marketRecord, ord *types.Order, packedFeedObs, packedGnotObs string) (types_v2.PriceData, uint64) {
	minTs := ord.CommitTime + 1
	var maxTs int64
	requireLatest := ord.OrderType != types.OrderMarket
	if ord.OrderType == types.OrderMarket && rec.cfg.MaxTickOffsetSec > 0 {
		maxTs = ord.CommitTime + rec.cfg.MaxTickOffsetSec
	}
	synPD, basePD, quotePD := resolveMarketPrice(cur, rec.cfg, packedFeedObs, minTs, maxTs, requireLatest)
	var gnotPrice uint64
	if ord.CollateralDenom == types.CollateralUGNOT {
		gnotPrice = resolveGnotPrice(cur, rec.cfg, basePD, quotePD, packedGnotObs, requireLatest)
	}
	return synPD, gnotPrice
}

func ExecuteOrder(cur realm, orderID uint64, packedFeedObs, packedGnotObs string) bool {
	raw := orders.Get(types.OrderKey(orderID))
	if raw == nil {
		panic(ErrOrderNotFound)
	}
	ord := raw.(*types.Order)
	rec, ok := getMarket(ord.MarketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	feedPD, gnotPrice := fetchPricesForOrder(cur, rec, ord, packedFeedObs, packedGnotObs)
	return settleOrderWithPrices(cur, ord, cur.Previous().Address(), feedPD, gnotPrice, time.Now().Unix(), runtime.ChainHeight())
}

// ExecuteOrderBatch settles up to MaxBatchSize pending orders sharing feedKey with a single oracle verification,
// applying Uniform Frequent Batch Auction (FBA) and CoW Batch Netting per market.
func ExecuteOrderBatch(cur realm, feedID, orderIDsCSV, packedFeedObs, packedGnotObs string) (int, int) {
	if strings.TrimSpace(orderIDsCSV) == "" {
		return 0, 0
	}
	parts := strings.Split(orderIDsCSV, ",")
	if len(parts) > types.MaxBatchSize {
		panic(ErrBatchTooLarge)
	}

	now := time.Now().Unix()
	height := runtime.ChainHeight()
	keeper := cur.Previous().Address()

	// Find tightest minTs across ready orders and require latest-or-newer oracle ticks if any conditional order is included.
	var minTs int64
	var minCondTs int64
	var hasMarket, hasCond bool
	var anyUgnot bool
	var refCfg types.MarketConfig
	hasRef := false
	seenIDs := make(map[uint64]bool)
	parsed := make([]*types.Order, 0, len(parts))

	for _, rawID := range parts {
		idStr := strings.TrimSpace(rawID)
		if idStr == "" {
			continue
		}
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || seenIDs[id] {
			continue
		}
		seenIDs[id] = true
		v := orders.Get(types.OrderKey(id))
		if v == nil {
			continue
		}
		ord := v.(*types.Order)
		rec, mOk := getMarket(ord.MarketID)
		if !mOk || rec.cfg.FeedKey() != feedID || paused || rec.cfg.Paused {
			continue
		}
		if height < ord.CommitHeight+rec.cfg.MinDelayBlocks {
			continue
		}
		if ord.OrderType == types.OrderMarket {
			if now > ord.ExpireTime {
				continue
			}
			hasMarket = true
			if ord.CommitTime+1 > minTs {
				minTs = ord.CommitTime + 1
			}
		} else {
			if ord.ExpireTime > 0 && now > ord.ExpireTime {
				continue
			}
			if !hasCond || ord.CommitTime+1 < minCondTs {
				minCondTs = ord.CommitTime + 1
			}
			hasCond = true
		}
		if !hasRef {
			refCfg = rec.cfg
			hasRef = true
		}
		if ord.CollateralDenom == types.CollateralUGNOT && rec.cfg.FeedID != "GNOT/USD" && rec.cfg.QuoteFeedID != "GNOT/USD" {
			anyUgnot = true
		}
		parsed = append(parsed, ord)
	}
	if len(parsed) == 0 {
		return 0, len(parts)
	}
	if !hasMarket && hasCond {
		minTs = minCondTs
	}

	feedPD, basePD, quotePD := resolveMarketPrice(cur, refCfg, packedFeedObs, minTs, 0, hasCond)
	var gnotPrice uint64
	if refCfg.FeedID == "GNOT/USD" {
		gnotPrice = basePD.Price
	} else if refCfg.QuoteFeedID == "GNOT/USD" {
		gnotPrice = quotePD.Price
	} else if anyUgnot {
		gnotPrice = resolveGnotPrice(cur, refCfg, basePD, quotePD, packedGnotObs, hasCond)
	}

	skipped := 0
	eligible := make([]*types.Order, 0, len(parsed))
	for _, ord := range parsed {
		rec, _ := getMarket(ord.MarketID)
		minLegTs := feedPD.Timestamp
		maxLegTs := feedPD.Timestamp
		if rec.cfg.IsRatio() {
			if basePD.Timestamp < minLegTs {
				minLegTs = basePD.Timestamp
			}
			if quotePD.Timestamp < minLegTs {
				minLegTs = quotePD.Timestamp
			}
			if basePD.Timestamp > maxLegTs {
				maxLegTs = basePD.Timestamp
			}
			if quotePD.Timestamp > maxLegTs {
				maxLegTs = quotePD.Timestamp
			}
		}
		if ord.OrderType == types.OrderMarket {
			if minLegTs <= ord.CommitTime || (rec.cfg.MaxTickOffsetSec > 0 && maxLegTs > ord.CommitTime+rec.cfg.MaxTickOffsetSec) {
				skipped++
				continue
			}
		} else if minLegTs <= ord.CommitTime || !checkTriggerCondition(ord, feedPD.Price) {
			skipped++
			continue
		}
		eligible = append(eligible, ord)
	}
	if len(eligible) == 0 {
		return 0, skipped
	}

	// Deterministic ascending OrderID order guarantees permutation invariance regardless of keeper CSV ordering.
	for i := 1; i < len(eligible); i++ {
		curOrd := eligible[i]
		j := i - 1
		for j >= 0 && eligible[j].OrderID > curOrd.OrderID {
			eligible[j+1] = eligible[j]
			j--
		}
		eligible[j+1] = curOrd
	}

	mktOrder := make([]string, 0, 4)
	byMarket := make(map[string][]*types.Order)
	for _, ord := range eligible {
		if _, exists := byMarket[ord.MarketID]; !exists {
			mktOrder = append(mktOrder, ord.MarketID)
		}
		byMarket[ord.MarketID] = append(byMarket[ord.MarketID], ord)
	}

	executed := 0
	for _, mID := range mktOrder {
		rec, _ := getMarket(mID)
		if rec.cfg.IsRatio() {
			checkRatioSkew(rec.cfg, basePD.Timestamp, quotePD.Timestamp)
		}
		mExec, mSkip := clearMarketBatch(cur, rec, byMarket[mID], keeper, feedPD, gnotPrice, now, height)
		executed += mExec
		skipped += mSkip
	}
	return executed, skipped
}

// --- Margin Management & Liquidation ---

func AddMargin(cur realm, marketID, side string, amount uint64) {
	runtime.AssertOriginCall()
	if paused {
		panic(ErrPaused)
	}
	normSide := types.NormalizeSide(side)
	if normSide == "" {
		panic(ErrInvalidOrder)
	}
	trader := cur.Previous().Address()
	posKey := types.PositionKey(trader, marketID, normSide)
	pRaw := positions.Get(posKey)
	if pRaw == nil {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)

	if pos.CollateralDenom == types.CollateralAUSDC {
		if amount == 0 {
			panic(ErrInvalidOrder)
		}
		nextColl, cOk := addU64(pos.CollateralAmt, amount)
		if !cOk {
			panic(ErrMathOverflow)
		}
		lp_vault.AddMarginAusdc(cross(cur), trader, amount)
		pos.CollateralAmt = nextColl
	} else {
		sent := unsafe.OriginSend().AmountOf("ugnot")
		if sent <= 0 {
			panic(ErrInvalidOrder)
		}
		amt := uint64(sent)
		nextColl, cOk := addU64(pos.CollateralAmt, amt)
		if !cOk {
			panic(ErrMathOverflow)
		}
		sendUgnot(cur, vaultAddr, amt)
		lp_vault.RecordMarginUgnot(cross(cur), amt)
		pos.CollateralAmt = nextColl
	}
	pos.LastUpdatedTime = time.Now().Unix()
	pos.LastUpdatedBlock = runtime.ChainHeight()
	chain.Emit("MarginAdded", "trader", trader.String(), "market_id", marketID, "side", normSide, "collateral_amt", strconv.FormatUint(pos.CollateralAmt, 10))
}

func RemoveMargin(cur realm, marketID, side string, amount uint64, packedFeedObs, packedGnotObs string) {
	if paused {
		panic(ErrPaused)
	}
	if amount == 0 {
		panic(ErrInvalidOrder)
	}
	normSide := types.NormalizeSide(side)
	if normSide == "" {
		panic(ErrInvalidOrder)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	trader := cur.Previous().Address()
	posKey := types.PositionKey(trader, marketID, normSide)
	pRaw := positions.Get(posKey)
	if pRaw == nil {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)
	if amount >= pos.CollateralAmt {
		panic(ErrLeverageExceeded)
	}

	now := time.Now().Unix()
	accrueMarket(rec, now)
	feedPD, basePD, quotePD := resolveMarketPrice(cur, rec.cfg, packedFeedObs, 0, 0, true)
	var gnotPrice uint64
	if pos.CollateralDenom == types.CollateralUGNOT {
		gnotPrice = resolveGnotPrice(cur, rec.cfg, basePD, quotePD, packedGnotObs, true)
	}

	candidate := *pos
	candidate.CollateralAmt -= amount
	eval, ok := math.EvaluatePosition(candidate, rec.state, rec.cfg, feedPD.Price, gnotPrice, lp_vault.UgnotFactorBps())
	if !ok || eval.Liquidatable || eval.SoftLiquidatable || eval.CollateralUSD < eval.InitMarginUSD || eval.EquityUSD.IsNeg() || eval.EquityUSD.Mag.Hi != 0 || eval.EquityUSD.Mag.Lo < eval.InitMarginUSD {
		panic(ErrLeverageExceeded)
	}

	pos.CollateralAmt = candidate.CollateralAmt
	pos.LastUpdatedTime = now
	pos.LastUpdatedBlock = runtime.ChainHeight()
	lp_vault.ReleaseMargin(cross(cur), trader, pos.CollateralDenom, amount)
	chain.Emit("MarginRemoved", "trader", trader.String(), "market_id", marketID, "side", normSide, "collateral_amt", strconv.FormatUint(pos.CollateralAmt, 10))
}

func liquidateSingle(cur realm, rec *marketRecord, pos *types.Position, keeper address, feedPD types_v2.PriceData, gnotPriceUSD uint64, now, height int64) bool {
	if paused || rec.cfg.Paused {
		panic(ErrPaused)
	}
	ugnotFactorBps := lp_vault.UgnotFactorBps()
	eval, ok := math.EvaluatePosition(*pos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, ugnotFactorBps)
	if !ok || (!eval.Liquidatable && !eval.SoftLiquidatable) {
		return false
	}

	bonusBps := rec.cfg.LiqBonusBps
	liqKind := "hard"
	if !eval.Liquidatable && eval.SoftLiquidatable {
		if trySoftPartialLiquidate(cur, rec, pos, eval, keeper, feedPD, gnotPriceUSD, ugnotFactorBps, now, height) {
			return true
		}
		_, _, escalate := math.ComputeSoftLiqSlice(pos.SizeUSD, pos.SizeBase, rec.cfg.SoftLiqCloseBps, rec.cfg.MinOrderSizeUSD)
		if escalate {
			return false
		}
		bonusBps = rec.cfg.SoftLiqBonusBps
		liqKind = "soft_full"
	}

	pnlExclFee, ok := eval.UnrealizedPnL.Sub(eval.FundingOwed)
	if !ok {
		panic(ErrMathOverflow)
	}
	totalLiqFeeUSD, ok := addU64(eval.BorrowOwed, eval.CloseFeeUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok := pnlExclFee.Sub(types_v2.I128FromUint64(totalLiqFeeUSD))
	if !ok {
		panic(ErrMathOverflow)
	}

	liqBonusUSD, ok := fp.MulDiv64Ceil(pos.SizeUSD, bonusBps, fp.BpsScale)
	if !ok {
		panic(ErrMathOverflow)
	}

	var badDebtAusdc uint64
	if pos.CollateralDenom == types.CollateralAUSDC {
		bonusAusdc, _ := fp.Usd8ToTokens6Ceil(liqBonusUSD)
		badDebtAusdc, _ = lp_vault.SettlePnLAusdcWithFee(cross(cur), pos.Trader, pos.CollateralAmt, pnlExclFee, totalLiqFeeUSD, true, bonusAusdc, keeper)
	} else {
		bonusUgnot, _ := math.UsdToCollateralCeil(types.CollateralUGNOT, liqBonusUSD, gnotPriceUSD)
		_, badDebtAusdc, _ = lp_vault.SettlePnLUgnotWithFee(cross(cur), pos.Trader, pos.CollateralAmt, pnlExclFee, totalLiqFeeUSD, gnotPriceUSD, true, bonusUgnot, keeper)
	}

	subMarketOI(rec, pos.Side == types.SideLong, pos.CollateralDenom, pos.SizeUSD, pos.SizeBase)

	positions.Remove(types.PositionKey(pos.Trader, pos.MarketID, pos.Side))
	liqFeeTotal := satAdd64(eval.CloseFeeUSD, liqBonusUSD)
	pushTrade(types.TradeRecord{
		OrderID:     0,
		Trader:      pos.Trader,
		MarketID:    pos.MarketID,
		Side:        pos.Side,
		OrderType:   "LIQ",
		ReduceOnly:  true,
		SizeUSD:     pos.SizeUSD,
		ExecPrice:   feedPD.Price,
		FeeUSD:      liqFeeTotal,
		FeeMode:     types.EffectiveFeeMode(pos.FeeMode),
		RealizedPnL: netPnL,
		Timestamp:   now,
		BlockHeight: height,
	})
	chain.Emit(
		"PositionLiquidated",
		"trader", pos.Trader.String(),
		"market_id", pos.MarketID,
		"side", pos.Side,
		"kind", liqKind,
		"liquidator", keeper.String(),
		"size_usd", strconv.FormatUint(pos.SizeUSD, 10),
		"fee_usd", strconv.FormatUint(liqFeeTotal, 10),
		"realized_pnl", netPnL.String(),
		"mark_price", strconv.FormatUint(feedPD.Price, 10),
		"bad_debt_ausdc", strconv.FormatUint(badDebtAusdc, 10),
	)
	return true
}

func Liquidate(cur realm, trader address, marketID, side, packedFeedObs, packedGnotObs string) {
	if paused {
		panic(ErrPaused)
	}
	normSide := types.NormalizeSide(side)
	if !trader.IsValid() || normSide == "" {
		panic(ErrInvalidOrder)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	pRaw := positions.Get(types.PositionKey(trader, marketID, normSide))
	if pRaw == nil {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)

	now := time.Now().Unix()
	accrueMarket(rec, now)
	feedPD, basePD, quotePD := resolveMarketPrice(cur, rec.cfg, packedFeedObs, 0, 0, true)
	var gnotPrice uint64
	if pos.CollateralDenom == types.CollateralUGNOT {
		gnotPrice = resolveGnotPrice(cur, rec.cfg, basePD, quotePD, packedGnotObs, true)
	}

	if !liquidateSingle(cur, rec, pos, cur.Previous().Address(), feedPD, gnotPrice, now, runtime.ChainHeight()) {
		panic(ErrNotLiquidatable)
	}
}

// LiquidateBatch liquidates multiple positions on marketID (`trader:SIDE,...`) with one oracle verification.
func LiquidateBatch(cur realm, marketID, specsCSV, packedFeedObs, packedGnotObs string) int {
	if paused {
		panic(ErrPaused)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	if strings.TrimSpace(specsCSV) == "" {
		return 0
	}
	specs := strings.Split(specsCSV, ",")
	if len(specs) > types.MaxBatchSize {
		panic(ErrBatchTooLarge)
	}

	now := time.Now().Unix()
	accrueMarket(rec, now)
	feedPD, basePD, quotePD := resolveMarketPrice(cur, rec.cfg, packedFeedObs, 0, 0, true)

	var gnotPrice uint64
	gnotFetched := false
	if rec.cfg.FeedID == "GNOT/USD" {
		gnotPrice = basePD.Price
		gnotFetched = true
	} else if rec.cfg.QuoteFeedID == "GNOT/USD" {
		gnotPrice = quotePD.Price
		gnotFetched = true
	}

	keeper := cur.Previous().Address()
	height := runtime.ChainHeight()
	count := 0

	for _, spec := range specs {
		parts := strings.Split(strings.TrimSpace(spec), ":")
		if len(parts) != 2 {
			continue
		}
		tr := address(strings.TrimSpace(parts[0]))
		sd := types.NormalizeSide(parts[1])
		if !tr.IsValid() || sd == "" {
			continue
		}
		pRaw := positions.Get(types.PositionKey(tr, marketID, sd))
		if pRaw == nil {
			continue
		}
		pos := pRaw.(*types.Position)
		if pos.CollateralDenom == types.CollateralUGNOT && !gnotFetched {
			gnotPrice = resolveGnotPrice(cur, rec.cfg, basePD, quotePD, packedGnotObs, true)
			gnotFetched = true
		}
		if liquidateSingle(cur, rec, pos, keeper, feedPD, gnotPrice, now, height) {
			count++
		}
	}
	return count
}

// --- LP Deposit / Withdraw with O(1) Aggregate uPnL ---

func parseBatchMap(packedBatch string) map[string]string {
	m := make(map[string]string)
	for _, rawLine := range strings.Split(packedBatch, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		idx := strings.IndexByte(line, '|')
		if idx <= 0 || idx >= len(line)-1 {
			continue
		}
		m[strings.TrimSpace(line[:idx])] = strings.TrimSpace(line[idx+1:])
	}
	return m
}

func computeAggregatePoolMetrics(cur realm, packedBatchObs string, now int64) (netUPnL types_v2.I128, totalReserved uint64) {
	batchMap := parseBatchMap(packedBatchObs)
	verifiedFeeds := make(map[string]types_v2.PriceData)
	var totalGross, totalNet uint64

	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		if rec.state.LongSizeUSD == 0 && rec.state.ShortSizeUSD == 0 {
			continue
		}
		accrueMarket(rec, now)
		mktGross, oiOk := addU64(rec.state.LongSizeUSD, rec.state.ShortSizeUSD)
		if !oiOk {
			panic(ErrMathOverflow)
		}
		var gOk, nOk bool
		totalGross, gOk = addU64(totalGross, mktGross)
		totalNet, nOk = addU64(totalNet, marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD))
		if !gOk || !nOk {
			panic(ErrMathOverflow)
		}

		basePD := resolveFeedFromBatch(cur, rec.cfg.FeedID, batchMap, verifiedFeeds)
		var quotePD types_v2.PriceData
		if rec.cfg.IsRatio() {
			quotePD = resolveFeedFromBatch(cur, rec.cfg.QuoteFeedID, batchMap, verifiedFeeds)
		}
		pd := computeSyntheticMarketPrice(rec.cfg, basePD, quotePD)

		mktUPnL, ok := math.MarketNetTraderUPnLUSD(rec.state, pd.Price)
		if !ok {
			panic(ErrMathOverflow)
		}
		netUPnL, ok = netUPnL.Add(mktUPnL)
		if !ok {
			panic(ErrMathOverflow)
		}
	}
	return netUPnL, effectiveReservedOI(totalGross, totalNet)
}

func DepositLP(cur realm, amountAusdc uint64, packedBatchObs string) uint64 {
	return DepositLPWithMinShares(cur, amountAusdc, 0, packedBatchObs)
}

func DepositLPWithMinShares(cur realm, amountAusdc, minSharesOut uint64, packedBatchObs string) uint64 {
	if lpCommitRequired {
		panic(ErrLPCommitRequired)
	}
	if paused || closeOnly {
		panic(ErrPaused)
	}
	netUPnL, _ := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	shares := lp_vault.MintLP(cross(cur), cur.Previous().Address(), amountAusdc, netUPnL)
	if shares < minSharesOut {
		panic(lp_vault.ErrSlippageExceeded)
	}
	return shares
}

func WithdrawLP(cur realm, sharesAlp, minOutAusdc uint64, packedBatchObs string) uint64 {
	if lpCommitRequired {
		panic(ErrLPCommitRequired)
	}
	if paused {
		panic(ErrPaused)
	}
	netUPnL, totalReserved := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	return lp_vault.BurnLP(cross(cur), cur.Previous().Address(), sharesAlp, minOutAusdc, netUPnL, totalReserved)
}

func DepositLPTranche(cur realm, tranche string, amountAusdc uint64, packedBatchObs string) uint64 {
	return DepositLPTrancheWithMinShares(cur, tranche, amountAusdc, 0, packedBatchObs)
}

func DepositLPTrancheWithMinShares(cur realm, tranche string, amountAusdc, minSharesOut uint64, packedBatchObs string) uint64 {
	if lpCommitRequired {
		panic(ErrLPCommitRequired)
	}
	if paused || closeOnly {
		panic(ErrPaused)
	}
	netUPnL, _ := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	shares := lp_vault.MintLPTranche(cross(cur), cur.Previous().Address(), tranche, amountAusdc, netUPnL)
	if shares < minSharesOut {
		panic(lp_vault.ErrSlippageExceeded)
	}
	return shares
}

func WithdrawLPTranche(cur realm, tranche string, shares, minOutAusdc uint64, packedBatchObs string) uint64 {
	if lpCommitRequired {
		panic(ErrLPCommitRequired)
	}
	if paused {
		panic(ErrPaused)
	}
	netUPnL, totalReserved := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	return lp_vault.BurnLPTranche(cross(cur), cur.Previous().Address(), tranche, shares, minOutAusdc, netUPnL, totalReserved)
}

// ComputeLiveSolvencyJSON calculates live vault solvency (including O(1) open trader uPnL) for PoR attestations.
func ComputeLiveSolvencyJSON(cur realm, packedBatchObs string) string {
	now := time.Now().Unix()
	netUPnL, _ := computeAggregatePoolMetrics(cur, packedBatchObs, now)
	batchMap := parseBatchMap(packedBatchObs)
	var gnotPrice uint64
	if packed, ok := batchMap["GNOT/USD"]; ok && packed != "" {
		gnotPrice = oracle_adapter.VerifyLatestOrNewer(cross(cur), "GNOT/USD", packed, 0, 0, 0).Price
	} else if pd, ok := oracle_adapter.ReadLatestBestEffort("GNOT/USD"); ok && pd.Price > 0 {
		gnotPrice = pd.Price
	}
	snap := lp_vault.GetSolvencySnapshot(netUPnL, gnotPrice)
	var b strings.Builder
	types.WriteSolvencyJSON(&b, snap)
	return b.String()
}
