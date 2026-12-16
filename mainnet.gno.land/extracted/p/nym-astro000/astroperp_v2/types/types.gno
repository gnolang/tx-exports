// Package types defines canonical structs, constants, keys, and JSON encoders
// shared across AstroPerp realms and pure math packages.
package types

import (
	"strconv"
	"strings"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
)

const (
	SideLong  = "LONG"
	SideShort = "SHORT"

	OrderMarket     = "MARKET"
	OrderLimit      = "LIMIT"
	OrderTakeProfit = "TP"
	OrderStopLoss   = "SL"

	StatusPending   = "PENDING"
	StatusExecuted  = "EXECUTED"
	StatusCancelled = "CANCELLED"

	CollateralAUSDC = "ausdc"
	CollateralUGNOT = "ugnot"

	FeeModeFlat     = "FLAT"
	FeeModePnLShare = "PNL_SHARE"

	TrancheJunior = "JUNIOR"
	TrancheSenior = "SENIOR"

	LPActionDeposit  = "DEPOSIT"
	LPActionWithdraw = "WITHDRAW"

	MaxRecentTrades = 32
	MaxBatchSize    = 32
)

// MarketConfig defines immutable/governance-controlled risk and execution bounds per market.
type MarketConfig struct {
	MarketID                 string
	FeedID                   string
	QuoteFeedID              string // empty for USD markets; e.g. "BTC/USD" for ETH-BTC ratio perp
	MaxLegSkewSec            int64  // max allowed |baseTs - quoteTs| for ratio markets (0 for single-leg)
	MaxLeverageBps           uint64 // 10000 = 1.00x
	MaintMarginBps           uint64 // e.g. 150 = 1.50%
	TakerFeeBps              uint64 // e.g. 6 = 0.06%
	LiqBonusBps              uint64 // e.g. 50 = 0.50%
	SkewScaleUSD             uint64 // 1e8 USD scale
	MaxFundingRatePerYearBps uint64 // e.g. 10000 = 100%/yr
	MaxBorrowRatePerYearBps  uint64 // e.g. 3000 = 30%/yr
	MaxLongOIUSD             uint64 // 1e8 USD scale
	MaxShortOIUSD            uint64 // 1e8 USD scale
	MinOrderSizeUSD          uint64 // 1e8 USD scale
	MinDelayBlocks           int64
	MaxTickOffsetSec         int64
	MaxSettleWindowSec       int64
	CowFeeDiscountBps        uint64 // bps discount on pro-rata CoW-matched fee
	PnLShareBps                uint64 // e.g. 1500 = 15% of positive realized PnL on PNL_SHARE mode (0 disables)
	PnLShareMinHoldSec         int64  // anti-spam hold guard; early close pays min 2x flat taker fee
	PnLShareMaxSkewBps         uint64 // max net skew % of SkewScaleUSD allowed for PNL_SHARE skew-increasing opens (0 = uncapped)
	CounterSkewFeeDiscountBps  uint64 // 0..10000 bps fee waiver on strictly skew-reducing notional
	CounterSkewMakerRebateBps  uint64 // 0..50 bps negative-fee rebate from lossRebateAusdc when discount == 10000
	LossRebateBps              uint64 // 0..5000 bps partial loss rebate on qualifying counter-skew closes
	LossRebateMinHoldSec       int64  // min hold seconds required for loss rebate eligibility
	LossRebateFundingSplitBps  uint64 // 0..5000 bps share of positive aUSDC funding diverted to lossRebateAusdc
	SoftLiqFactorBps           uint64 // 0 disables; otherwise 10001..30000 multiple of MaintMarginBps in bps
	SoftLiqCloseBps            uint64 // 500..5000 fraction of SizeUSD/SizeBase trimmed per soft step
	SoftLiqBonusBps            uint64 // 0..LiqBonusBps keeper bonus bps on closedUSD during soft liquidation
	CowTraderWindowSec         int64  // rolling anti-wash CoW discount window per (trader, market); 0 disables
	CowTraderWindowCapUSD      uint64 // max CoW fee-discount matched volume per trader per window; 0 uncapped
	CowTraderCooldownSec       int64  // min seconds between discounted CoW matches per (trader, market); 0 disables
	CowFlipCooldownSec         int64  // min seconds before opposing side CoW discount per (trader, market); 0 disables
	CowPairCooldownSec         int64  // min seconds between repeat 2-party CoW discounts on same pair; 0 disables
	MaxUgnotLongOIUSD          uint64 // per-market ugnot-collateral LONG OI cap (1e8 USD; 0 uncapped)
	MaxUgnotShortOIUSD         uint64 // per-market ugnot-collateral SHORT OI cap (1e8 USD; 0 uncapped)
	Paused                     bool
	ReduceOnly                 bool
}

// IsRatio returns true when the market prices baseFeed / quoteFeed synthetically.
func (c MarketConfig) IsRatio() bool {
	return c.QuoteFeedID != ""
}

// FeedKey returns the canonical batch-grouping key for oracle settlements.
func (c MarketConfig) FeedKey() string {
	if c.QuoteFeedID == "" {
		return c.FeedID
	}
	return c.FeedID + ":" + c.QuoteFeedID
}

// MarketState tracks open interest and cumulative funding/borrow indices in O(1) storage.
type MarketState struct {
	LongSizeUSD        uint64
	LongSizeBase       uint64
	ShortSizeUSD       uint64
	ShortSizeBase      uint64
	CumFundingLong     types_v2.I128
	CumFundingShort    types_v2.I128
	CumBorrowLong      types_v2.U128
	CumBorrowShort     types_v2.U128
	LastAccrualTime    int64
	TotalCowMatchedUSD    uint64
	TotalCowFeeSavedUSD   uint64
	TotalCowBatches       uint64
	TotalPnLShareFeesUSD  uint64
	TotalSkewFeeWaivedUSD uint64
	TotalMakerRebatesUSD  uint64
	TotalLossRebatesUSD   uint64
	TotalSoftLiqCount     uint64
	TotalSoftLiqClosedUSD uint64
	LongUgnotSizeUSD      uint64
	ShortUgnotSizeUSD     uint64
	TotalRfqVolumeUSD     uint64
	TotalRfqCount         uint64
}

// Position represents an isolated-margin perpetual position for (Trader, MarketID, Side).
type Position struct {
	Trader             address
	MarketID           string
	Side               string
	CollateralDenom    string
	CollateralAmt      uint64 // 1e6 token units (aUSDC or ugnot)
	SizeUSD            uint64 // 1e8 USD entry notional
	SizeBase           uint64 // 1e8 base asset units
	EntryPrice         uint64 // 1e8 USD
	EntryOraclePrice   uint64 // 1e8 USD oracle mark price at open / weighted increase
	EntryFundingCum    types_v2.I128
	EntryBorrowCum     types_v2.U128
	FeeMode            string // FLAT | PNL_SHARE
	PnLShareBps        uint64 // snapshot locked at open/upgrade
	OpenedAtTime       int64  // anchor for PNL_SHARE / LossRebate min-hold guards
	SkewRebateEligible bool   // true if opened/increased strictly counter-skew in FLAT mode
	OpenFeesPaidUSD    uint64 // cumulative open/increase fees paid on this position (1e8 USD)
	MakerRebatesUSD    uint64 // cumulative counter-skew maker rebates credited on opens (1e8 USD)
	LastUpdatedTime    int64
	LastUpdatedBlock   int64
}

// Order captures a pending 2-phase commit-reveal or conditional order.
type Order struct {
	OrderID         uint64
	Trader          address
	MarketID        string
	Side            string
	OrderType       string // MARKET | LIMIT | TP | SL
	ReduceOnly      bool
	CollateralDenom string // ausdc | ugnot
	CollateralDelta uint64 // 1e6 units locked as pending collateral
	ExecFeeUgnot    uint64 // 1e6 ugnot execution bounty for keeper
	SizeDeltaUSD    uint64 // 1e8 USD
	TriggerPrice    uint64 // 1e8 USD (for LIMIT/TP/SL)
	AcceptablePrice uint64 // 1e8 USD directional slippage bound
	FeeMode         string // FLAT | PNL_SHARE
	CommitHeight    int64
	CommitTime      int64
	ExpireTime      int64
	Status          string
}

// LPRequest captures a queued 2-phase commit-reveal LP deposit or withdrawal request.
type LPRequest struct {
	RequestID    uint64
	Provider     address
	Action       string // DEPOSIT | WITHDRAW
	Tranche      string // JUNIOR | SENIOR
	Amount       uint64 // aUSDC (DEPOSIT) or LP shares (WITHDRAW)
	MinOut       uint64 // min ALP shares (DEPOSIT) or min aUSDC payout (WITHDRAW)
	ExecFeeUgnot uint64
	CommitHeight int64
	CommitTime   int64
	Status       string
}

// TradeRecord captures a recently settled trade for the bounded ring buffer and GnoWeb Render().
type TradeRecord struct {
	OrderID       uint64
	Trader        address
	MarketID      string
	Side          string
	OrderType     string
	ReduceOnly    bool
	SizeUSD       uint64
	ExecPrice     uint64
	FeeUSD        uint64
	CowMatchedUSD uint64
	RebateUSD     uint64
	FeeMode       string
	RealizedPnL   types_v2.I128
	Timestamp     int64
	BlockHeight   int64
}

// SolvencySnapshot summarizes LP vault assets and liabilities in 1e8 USD precision for Astro PoR compatibility.
type SolvencySnapshot struct {
	TotalAssetsUSD      uint64
	PoolEquityUSD       uint64
	TotalLiabilitiesUSD uint64
	SeniorPoolUSD       uint64
	JuniorPoolUSD       uint64
	UnpaidClaimsUSD     uint64
	TraderMarginsUSD    uint64
	PendingUSD          uint64
	InsuranceUSD        uint64
	LossRebateUSD       uint64
	ProtocolFeesUSD     uint64
	NetTraderUPnLUSD    types_v2.I128
	TreasuryUgnot       uint64
	BackingRatioBps     uint64
	Timestamp           int64
	BlockHeight         int64
}

// NormalizeSide canonicalizes LONG / SHORT or returns "".
func NormalizeSide(raw string) string {
	s := strings.ToUpper(strings.TrimSpace(raw))
	if s == SideLong || s == SideShort {
		return s
	}
	return ""
}

// NormalizeOrderType canonicalizes MARKET / LIMIT / TP / SL or returns "".
func NormalizeOrderType(raw string) string {
	s := strings.ToUpper(strings.TrimSpace(raw))
	switch s {
	case OrderMarket, OrderLimit, OrderTakeProfit, OrderStopLoss:
		return s
	default:
		return ""
	}
}

// NormalizeCollateral canonicalizes ausdc / ugnot or returns "".
func NormalizeCollateral(raw string) string {
	s := strings.ToLower(strings.TrimSpace(raw))
	switch s {
	case CollateralAUSDC, CollateralUGNOT:
		return s
	default:
		return ""
	}
}

// NormalizeFeeMode canonicalizes FLAT / PNL_SHARE or returns "".
func NormalizeFeeMode(raw string) string {
	s := strings.ToUpper(strings.TrimSpace(raw))
	switch s {
	case FeeModeFlat, FeeModePnLShare:
		return s
	default:
		return ""
	}
}

// EffectiveFeeMode defaults empty or unknown fee modes to FeeModeFlat.
func EffectiveFeeMode(raw string) string {
	if raw == FeeModePnLShare {
		return FeeModePnLShare
	}
	return FeeModeFlat
}

// NormalizeTranche canonicalizes JUNIOR (or ALP) / SENIOR (or sALP), returning "" if invalid.
func NormalizeTranche(raw string) string {
	s := strings.ToUpper(strings.TrimSpace(raw))
	switch s {
	case TrancheJunior, "ALP":
		return TrancheJunior
	case TrancheSenior, "SALP":
		return TrancheSenior
	default:
		return ""
	}
}

// OrderKey formats a deterministic 20-digit zero-padded AVL key for orderID.
func OrderKey(orderID uint64) string {
	s := strconv.FormatUint(orderID, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

// LPRequestKey formats a deterministic 20-digit zero-padded AVL key for requestID.
func LPRequestKey(requestID uint64) string {
	return "lpreq:" + OrderKey(requestID)
}

// PositionKey formats the unique isolated-margin AVL key for (trader, marketID, side).
func PositionKey(trader address, marketID, side string) string {
	return trader.String() + "|" + marketID + "|" + side
}

// WriteMarketJSON appends JSON for cfg and state into b.
func WriteMarketJSON(b *strings.Builder, cfg MarketConfig, st MarketState) {
	b.WriteString(`{"market_id":"`)
	b.WriteString(types_v2.EscapeJSON(cfg.MarketID))
	b.WriteString(`","feed_id":"`)
	b.WriteString(types_v2.EscapeJSON(cfg.FeedID))
	b.WriteString(`","max_leverage_bps":`)
	b.WriteString(strconv.FormatUint(cfg.MaxLeverageBps, 10))
	b.WriteString(`,"maint_margin_bps":`)
	b.WriteString(strconv.FormatUint(cfg.MaintMarginBps, 10))
	b.WriteString(`,"taker_fee_bps":`)
	b.WriteString(strconv.FormatUint(cfg.TakerFeeBps, 10))
	b.WriteString(`,"liq_bonus_bps":`)
	b.WriteString(strconv.FormatUint(cfg.LiqBonusBps, 10))
	b.WriteString(`,"skew_scale_usd":`)
	b.WriteString(strconv.FormatUint(cfg.SkewScaleUSD, 10))
	b.WriteString(`,"max_funding_rate_per_year_bps":`)
	b.WriteString(strconv.FormatUint(cfg.MaxFundingRatePerYearBps, 10))
	b.WriteString(`,"max_borrow_rate_per_year_bps":`)
	b.WriteString(strconv.FormatUint(cfg.MaxBorrowRatePerYearBps, 10))
	b.WriteString(`,"max_long_oi_usd":`)
	b.WriteString(strconv.FormatUint(cfg.MaxLongOIUSD, 10))
	b.WriteString(`,"max_short_oi_usd":`)
	b.WriteString(strconv.FormatUint(cfg.MaxShortOIUSD, 10))
	b.WriteString(`,"min_order_size_usd":`)
	b.WriteString(strconv.FormatUint(cfg.MinOrderSizeUSD, 10))
	b.WriteString(`,"min_delay_blocks":`)
	b.WriteString(strconv.FormatInt(cfg.MinDelayBlocks, 10))
	b.WriteString(`,"max_tick_offset_sec":`)
	b.WriteString(strconv.FormatInt(cfg.MaxTickOffsetSec, 10))
	b.WriteString(`,"max_settle_window_sec":`)
	b.WriteString(strconv.FormatInt(cfg.MaxSettleWindowSec, 10))
	b.WriteString(`,"paused":`)
	b.WriteString(strconv.FormatBool(cfg.Paused))
	b.WriteString(`,"reduce_only":`)
	b.WriteString(strconv.FormatBool(cfg.ReduceOnly))
	b.WriteString(`,"long_size_usd":`)
	b.WriteString(strconv.FormatUint(st.LongSizeUSD, 10))
	b.WriteString(`,"long_size_base":`)
	b.WriteString(strconv.FormatUint(st.LongSizeBase, 10))
	b.WriteString(`,"short_size_usd":`)
	b.WriteString(strconv.FormatUint(st.ShortSizeUSD, 10))
	b.WriteString(`,"short_size_base":`)
	b.WriteString(strconv.FormatUint(st.ShortSizeBase, 10))
	b.WriteString(`,"cum_funding_long":"`)
	b.WriteString(st.CumFundingLong.String())
	b.WriteString(`","cum_funding_short":"`)
	b.WriteString(st.CumFundingShort.String())
	b.WriteString(`","cum_borrow_long":"`)
	b.WriteString(types_v2.I128FromU128(st.CumBorrowLong, false).String())
	b.WriteString(`","cum_borrow_short":"`)
	b.WriteString(types_v2.I128FromU128(st.CumBorrowShort, false).String())
	b.WriteString(`","last_accrual_time":`)
	b.WriteString(strconv.FormatInt(st.LastAccrualTime, 10))
	b.WriteString(`,"cow_fee_discount_bps":`)
	b.WriteString(strconv.FormatUint(cfg.CowFeeDiscountBps, 10))
	b.WriteString(`,"total_cow_matched_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalCowMatchedUSD, 10))
	b.WriteString(`,"total_cow_fee_saved_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalCowFeeSavedUSD, 10))
	b.WriteString(`,"total_cow_batches":`)
	b.WriteString(strconv.FormatUint(st.TotalCowBatches, 10))
	b.WriteString(`,"quote_feed_id":"`)
	b.WriteString(types_v2.EscapeJSON(cfg.QuoteFeedID))
	b.WriteString(`","max_leg_skew_sec":`)
	b.WriteString(strconv.FormatInt(cfg.MaxLegSkewSec, 10))
	b.WriteString(`,"is_ratio":`)
	b.WriteString(strconv.FormatBool(cfg.IsRatio()))
	b.WriteString(`,"feed_key":"`)
	b.WriteString(types_v2.EscapeJSON(cfg.FeedKey()))
	b.WriteString(`","pnl_share_bps":`)
	b.WriteString(strconv.FormatUint(cfg.PnLShareBps, 10))
	b.WriteString(`,"pnl_share_min_hold_sec":`)
	b.WriteString(strconv.FormatInt(cfg.PnLShareMinHoldSec, 10))
	b.WriteString(`,"pnl_share_max_skew_bps":`)
	b.WriteString(strconv.FormatUint(cfg.PnLShareMaxSkewBps, 10))
	b.WriteString(`,"total_pnl_share_fees_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalPnLShareFeesUSD, 10))
	b.WriteString(`,"counter_skew_fee_discount_bps":`)
	b.WriteString(strconv.FormatUint(cfg.CounterSkewFeeDiscountBps, 10))
	b.WriteString(`,"counter_skew_maker_rebate_bps":`)
	b.WriteString(strconv.FormatUint(cfg.CounterSkewMakerRebateBps, 10))
	b.WriteString(`,"loss_rebate_bps":`)
	b.WriteString(strconv.FormatUint(cfg.LossRebateBps, 10))
	b.WriteString(`,"loss_rebate_min_hold_sec":`)
	b.WriteString(strconv.FormatInt(cfg.LossRebateMinHoldSec, 10))
	b.WriteString(`,"loss_rebate_funding_split_bps":`)
	b.WriteString(strconv.FormatUint(cfg.LossRebateFundingSplitBps, 10))
	b.WriteString(`,"total_skew_fee_waived_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalSkewFeeWaivedUSD, 10))
	b.WriteString(`,"total_maker_rebates_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalMakerRebatesUSD, 10))
	b.WriteString(`,"total_loss_rebates_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalLossRebatesUSD, 10))
	b.WriteString(`,"soft_liq_factor_bps":`)
	b.WriteString(strconv.FormatUint(cfg.SoftLiqFactorBps, 10))
	b.WriteString(`,"soft_liq_close_bps":`)
	b.WriteString(strconv.FormatUint(cfg.SoftLiqCloseBps, 10))
	b.WriteString(`,"soft_liq_bonus_bps":`)
	b.WriteString(strconv.FormatUint(cfg.SoftLiqBonusBps, 10))
	b.WriteString(`,"total_soft_liq_count":`)
	b.WriteString(strconv.FormatUint(st.TotalSoftLiqCount, 10))
	b.WriteString(`,"total_soft_liq_closed_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalSoftLiqClosedUSD, 10))
	b.WriteString(`,"cow_trader_window_sec":`)
	b.WriteString(strconv.FormatInt(cfg.CowTraderWindowSec, 10))
	b.WriteString(`,"cow_trader_window_cap_usd":`)
	b.WriteString(strconv.FormatUint(cfg.CowTraderWindowCapUSD, 10))
	b.WriteString(`,"cow_trader_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(cfg.CowTraderCooldownSec, 10))
	b.WriteString(`,"cow_flip_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(cfg.CowFlipCooldownSec, 10))
	b.WriteString(`,"cow_pair_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(cfg.CowPairCooldownSec, 10))
	b.WriteString(`,"max_ugnot_long_oi_usd":`)
	b.WriteString(strconv.FormatUint(cfg.MaxUgnotLongOIUSD, 10))
	b.WriteString(`,"max_ugnot_short_oi_usd":`)
	b.WriteString(strconv.FormatUint(cfg.MaxUgnotShortOIUSD, 10))
	b.WriteString(`,"long_ugnot_size_usd":`)
	b.WriteString(strconv.FormatUint(st.LongUgnotSizeUSD, 10))
	b.WriteString(`,"short_ugnot_size_usd":`)
	b.WriteString(strconv.FormatUint(st.ShortUgnotSizeUSD, 10))
	b.WriteString(`,"total_rfq_volume_usd":`)
	b.WriteString(strconv.FormatUint(st.TotalRfqVolumeUSD, 10))
	b.WriteString(`,"total_rfq_count":`)
	b.WriteString(strconv.FormatUint(st.TotalRfqCount, 10))
	b.WriteByte('}')
}

// WriteLPRequestJSON appends JSON for an LP queue request r into b.
func WriteLPRequestJSON(b *strings.Builder, r LPRequest) {
	b.WriteString(`{"request_id":`)
	b.WriteString(strconv.FormatUint(r.RequestID, 10))
	b.WriteString(`,"provider":"`)
	b.WriteString(types_v2.EscapeJSON(r.Provider.String()))
	b.WriteString(`","action":"`)
	b.WriteString(types_v2.EscapeJSON(r.Action))
	b.WriteString(`","tranche":"`)
	b.WriteString(types_v2.EscapeJSON(r.Tranche))
	b.WriteString(`","amount":`)
	b.WriteString(strconv.FormatUint(r.Amount, 10))
	b.WriteString(`,"min_out":`)
	b.WriteString(strconv.FormatUint(r.MinOut, 10))
	b.WriteString(`,"exec_fee_ugnot":`)
	b.WriteString(strconv.FormatUint(r.ExecFeeUgnot, 10))
	b.WriteString(`,"commit_height":`)
	b.WriteString(strconv.FormatInt(r.CommitHeight, 10))
	b.WriteString(`,"commit_time":`)
	b.WriteString(strconv.FormatInt(r.CommitTime, 10))
	b.WriteString(`,"status":"`)
	b.WriteString(types_v2.EscapeJSON(r.Status))
	b.WriteString(`"}`)
}

// WritePositionJSON appends JSON for p into b.
func WritePositionJSON(b *strings.Builder, p Position) {
	b.WriteString(`{"trader":"`)
	b.WriteString(types_v2.EscapeJSON(p.Trader.String()))
	b.WriteString(`","market_id":"`)
	b.WriteString(types_v2.EscapeJSON(p.MarketID))
	b.WriteString(`","side":"`)
	b.WriteString(p.Side)
	b.WriteString(`","collateral_denom":"`)
	b.WriteString(types_v2.EscapeJSON(p.CollateralDenom))
	b.WriteString(`","collateral_amt":`)
	b.WriteString(strconv.FormatUint(p.CollateralAmt, 10))
	b.WriteString(`,"size_usd":`)
	b.WriteString(strconv.FormatUint(p.SizeUSD, 10))
	b.WriteString(`,"size_base":`)
	b.WriteString(strconv.FormatUint(p.SizeBase, 10))
	b.WriteString(`,"entry_price":`)
	b.WriteString(strconv.FormatUint(p.EntryPrice, 10))
	b.WriteString(`,"entry_funding_cum":"`)
	b.WriteString(p.EntryFundingCum.String())
	b.WriteString(`","entry_borrow_cum":"`)
	b.WriteString(types_v2.I128FromU128(p.EntryBorrowCum, false).String())
	b.WriteString(`","last_updated_time":`)
	b.WriteString(strconv.FormatInt(p.LastUpdatedTime, 10))
	b.WriteString(`,"last_updated_block":`)
	b.WriteString(strconv.FormatInt(p.LastUpdatedBlock, 10))
	b.WriteString(`,"fee_mode":"`)
	b.WriteString(EffectiveFeeMode(p.FeeMode))
	b.WriteString(`","pnl_share_bps":`)
	b.WriteString(strconv.FormatUint(p.PnLShareBps, 10))
	b.WriteString(`,"opened_at_time":`)
	b.WriteString(strconv.FormatInt(p.OpenedAtTime, 10))
	b.WriteString(`,"skew_rebate_eligible":`)
	b.WriteString(strconv.FormatBool(p.SkewRebateEligible))
	b.WriteString(`,"open_fees_paid_usd":`)
	b.WriteString(strconv.FormatUint(p.OpenFeesPaidUSD, 10))
	b.WriteString(`,"maker_rebates_usd":`)
	b.WriteString(strconv.FormatUint(p.MakerRebatesUSD, 10))
	b.WriteByte('}')
}

// WriteOrderJSON appends JSON for o into b.
func WriteOrderJSON(b *strings.Builder, o Order) {
	b.WriteString(`{"order_id":`)
	b.WriteString(strconv.FormatUint(o.OrderID, 10))
	b.WriteString(`,"trader":"`)
	b.WriteString(types_v2.EscapeJSON(o.Trader.String()))
	b.WriteString(`","market_id":"`)
	b.WriteString(types_v2.EscapeJSON(o.MarketID))
	b.WriteString(`","side":"`)
	b.WriteString(o.Side)
	b.WriteString(`","order_type":"`)
	b.WriteString(o.OrderType)
	b.WriteString(`","reduce_only":`)
	b.WriteString(strconv.FormatBool(o.ReduceOnly))
	b.WriteString(`,"collateral_denom":"`)
	b.WriteString(types_v2.EscapeJSON(o.CollateralDenom))
	b.WriteString(`","collateral_delta":`)
	b.WriteString(strconv.FormatUint(o.CollateralDelta, 10))
	b.WriteString(`,"exec_fee_ugnot":`)
	b.WriteString(strconv.FormatUint(o.ExecFeeUgnot, 10))
	b.WriteString(`,"size_delta_usd":`)
	b.WriteString(strconv.FormatUint(o.SizeDeltaUSD, 10))
	b.WriteString(`,"trigger_price":`)
	b.WriteString(strconv.FormatUint(o.TriggerPrice, 10))
	b.WriteString(`,"acceptable_price":`)
	b.WriteString(strconv.FormatUint(o.AcceptablePrice, 10))
	b.WriteString(`,"commit_height":`)
	b.WriteString(strconv.FormatInt(o.CommitHeight, 10))
	b.WriteString(`,"commit_time":`)
	b.WriteString(strconv.FormatInt(o.CommitTime, 10))
	b.WriteString(`,"expire_time":`)
	b.WriteString(strconv.FormatInt(o.ExpireTime, 10))
	b.WriteString(`,"status":"`)
	b.WriteString(o.Status)
	b.WriteString(`","fee_mode":"`)
	b.WriteString(EffectiveFeeMode(o.FeeMode))
	b.WriteString(`"}`)
}

// WriteTradeJSON appends JSON for r into b.
func WriteTradeJSON(b *strings.Builder, r TradeRecord) {
	b.WriteString(`{"order_id":`)
	b.WriteString(strconv.FormatUint(r.OrderID, 10))
	b.WriteString(`,"trader":"`)
	b.WriteString(types_v2.EscapeJSON(r.Trader.String()))
	b.WriteString(`","market_id":"`)
	b.WriteString(types_v2.EscapeJSON(r.MarketID))
	b.WriteString(`","side":"`)
	b.WriteString(r.Side)
	b.WriteString(`","order_type":"`)
	b.WriteString(r.OrderType)
	b.WriteString(`","reduce_only":`)
	b.WriteString(strconv.FormatBool(r.ReduceOnly))
	b.WriteString(`,"size_usd":`)
	b.WriteString(strconv.FormatUint(r.SizeUSD, 10))
	b.WriteString(`,"exec_price":`)
	b.WriteString(strconv.FormatUint(r.ExecPrice, 10))
	b.WriteString(`,"fee_usd":`)
	b.WriteString(strconv.FormatUint(r.FeeUSD, 10))
	b.WriteString(`,"cow_matched_usd":`)
	b.WriteString(strconv.FormatUint(r.CowMatchedUSD, 10))
	b.WriteString(`,"rebate_usd":`)
	b.WriteString(strconv.FormatUint(r.RebateUSD, 10))
	b.WriteString(`,"fee_mode":"`)
	b.WriteString(EffectiveFeeMode(r.FeeMode))
	b.WriteString(`","realized_pnl":"`)
	b.WriteString(r.RealizedPnL.String())
	b.WriteString(`","timestamp":`)
	b.WriteString(strconv.FormatInt(r.Timestamp, 10))
	b.WriteString(`,"block_height":`)
	b.WriteString(strconv.FormatInt(r.BlockHeight, 10))
	b.WriteByte('}')
}

// WriteSolvencyJSON appends JSON for s into b.
func WriteSolvencyJSON(b *strings.Builder, s SolvencySnapshot) {
	b.WriteString(`{"total_assets_usd":`)
	b.WriteString(strconv.FormatUint(s.TotalAssetsUSD, 10))
	b.WriteString(`,"pool_equity_usd":`)
	b.WriteString(strconv.FormatUint(s.PoolEquityUSD, 10))
	b.WriteString(`,"total_liabilities_usd":`)
	b.WriteString(strconv.FormatUint(s.TotalLiabilitiesUSD, 10))
	b.WriteString(`,"senior_pool_usd":`)
	b.WriteString(strconv.FormatUint(s.SeniorPoolUSD, 10))
	b.WriteString(`,"junior_pool_usd":`)
	b.WriteString(strconv.FormatUint(s.JuniorPoolUSD, 10))
	b.WriteString(`,"unpaid_claims_usd":`)
	b.WriteString(strconv.FormatUint(s.UnpaidClaimsUSD, 10))
	b.WriteString(`,"trader_margins_usd":`)
	b.WriteString(strconv.FormatUint(s.TraderMarginsUSD, 10))
	b.WriteString(`,"pending_usd":`)
	b.WriteString(strconv.FormatUint(s.PendingUSD, 10))
	b.WriteString(`,"insurance_usd":`)
	b.WriteString(strconv.FormatUint(s.InsuranceUSD, 10))
	b.WriteString(`,"loss_rebate_usd":`)
	b.WriteString(strconv.FormatUint(s.LossRebateUSD, 10))
	b.WriteString(`,"protocol_fees_usd":`)
	b.WriteString(strconv.FormatUint(s.ProtocolFeesUSD, 10))
	b.WriteString(`,"net_trader_upnl_usd":"`)
	b.WriteString(s.NetTraderUPnLUSD.String())
	b.WriteString(`","treasury_ugnot":`)
	b.WriteString(strconv.FormatUint(s.TreasuryUgnot, 10))
	b.WriteString(`,"backing_ratio_bps":`)
	b.WriteString(strconv.FormatUint(s.BackingRatioBps, 10))
	b.WriteString(`,"timestamp":`)
	b.WriteString(strconv.FormatInt(s.Timestamp, 10))
	b.WriteString(`,"block_height":`)
	b.WriteString(strconv.FormatInt(s.BlockHeight, 10))
	b.WriteByte('}')
}
