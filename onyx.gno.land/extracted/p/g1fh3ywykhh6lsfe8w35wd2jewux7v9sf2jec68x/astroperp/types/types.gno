// Package types defines canonical structs, constants, keys, and JSON encoders
// shared across AstroPerp realms and pure math packages.
package types

import (
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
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

	MaxRecentTrades = 32
	MaxBatchSize    = 32
)

// MarketConfig defines immutable/governance-controlled risk and execution bounds per market.
type MarketConfig struct {
	MarketID                 string
	FeedID                   string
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
	Paused                   bool
	ReduceOnly               bool
}

// MarketState tracks open interest and cumulative funding/borrow indices in O(1) storage.
type MarketState struct {
	LongSizeUSD      uint64
	LongSizeBase     uint64
	ShortSizeUSD     uint64
	ShortSizeBase    uint64
	CumFundingLong   types_v2.I128
	CumFundingShort  types_v2.I128
	CumBorrowLong    types_v2.U128
	CumBorrowShort   types_v2.U128
	LastAccrualTime  int64
}

// Position represents an isolated-margin perpetual position for (Trader, MarketID, Side).
type Position struct {
	Trader           address
	MarketID         string
	Side             string
	CollateralDenom  string
	CollateralAmt    uint64 // 1e6 token units (aUSDC or ugnot)
	SizeUSD          uint64 // 1e8 USD entry notional
	SizeBase         uint64 // 1e8 base asset units
	EntryPrice       uint64 // 1e8 USD
	EntryFundingCum  types_v2.I128
	EntryBorrowCum   types_v2.U128
	LastUpdatedTime  int64
	LastUpdatedBlock int64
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
	CommitHeight    int64
	CommitTime      int64
	ExpireTime      int64
	Status          string
}

// TradeRecord captures a recently settled trade for the bounded ring buffer and GnoWeb Render().
type TradeRecord struct {
	OrderID     uint64
	Trader      address
	MarketID    string
	Side        string
	OrderType   string
	ReduceOnly  bool
	SizeUSD     uint64
	ExecPrice   uint64
	FeeUSD      uint64
	RealizedPnL types_v2.I128
	Timestamp   int64
	BlockHeight int64
}

// SolvencySnapshot summarizes LP vault assets and liabilities in 1e8 USD precision for Astro PoR compatibility.
type SolvencySnapshot struct {
	TotalAssetsUSD      uint64
	PoolEquityUSD       uint64
	TraderMarginsUSD    uint64
	PendingUSD          uint64
	InsuranceUSD        uint64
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

// OrderKey formats a deterministic 20-digit zero-padded AVL key for orderID.
func OrderKey(orderID uint64) string {
	s := strconv.FormatUint(orderID, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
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
	b.WriteByte('}')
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
	b.WriteString(`,"realized_pnl":"`)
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
	b.WriteString(`,"trader_margins_usd":`)
	b.WriteString(strconv.FormatUint(s.TraderMarginsUSD, 10))
	b.WriteString(`,"pending_usd":`)
	b.WriteString(strconv.FormatUint(s.PendingUSD, 10))
	b.WriteString(`,"insurance_usd":`)
	b.WriteString(strconv.FormatUint(s.InsuranceUSD, 10))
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
