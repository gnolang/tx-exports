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

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/lp_vault"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/oracle_adapter"
)

const (
	DefaultInitialAdmin          = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultMinExecFeeUgnot       = uint64(100_000) // 0.10 GNOT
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
	ErrMissingPriceFeed  = errors.New("engine: missing packed price for active market")
	ErrMathOverflow      = errors.New("engine: fixed-point math overflow")
)

type marketRecord struct {
	cfg   types.MarketConfig
	state types.MarketState
}

var (
	selfAddr address
	vaultAddr address

	admin        address
	pendingAdmin address
	guardian     address
	paused       bool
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
	vaultAddr = chain.PackageAddress("gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/lp_vault")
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
	v, ok := markets.Get(marketID)
	if !ok {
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
	minExecFeeUgnot = fee
	chain.Emit("MinExecFeeUpdated", "min_exec_fee_ugnot", strconv.FormatUint(fee, 10))
}

func SetVaultAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	vaultAddr = addr
	chain.Emit("VaultAddressUpdated", "vault", addr.String())
}

func validateMarketCfg(cfg types.MarketConfig) {
	if strings.TrimSpace(cfg.MarketID) == "" || len(cfg.MarketID) > MaxFeedIDLen ||
		strings.TrimSpace(cfg.FeedID) == "" || len(cfg.FeedID) > MaxFeedIDLen {
		panic(ErrInvalidConfig)
	}
	if cfg.MaxLeverageBps < fp.BpsScale || cfg.MaintMarginBps == 0 || cfg.MaintMarginBps >= fp.BpsScale ||
		cfg.TakerFeeBps > 500 || cfg.LiqBonusBps > 1000 || cfg.SkewScaleUSD == 0 ||
		cfg.MinDelayBlocks < 0 || cfg.MaxSettleWindowSec <= 0 || cfg.MaxTickOffsetSec <= 0 {
		panic(ErrInvalidConfig)
	}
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

// --- Funding & Borrow Accrual ---

func accrueMarket(rec *marketRecord, now int64) {
	if now <= rec.state.LastAccrualTime {
		return
	}
	elapsed := now - rec.state.LastAccrualTime
	// Conservative equity floor using pool aUSDC without open uPnL iteration
	poolEqUSD, _ := fp.Tokens6ToUsd8(lp_vault.LPPoolAusdc())
	dFL, dFS, dBL, dBS, ok := math.ComputeAccrualDeltas(rec.state, rec.cfg, poolEqUSD, elapsed)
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
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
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
	if (closeOnly || rec.cfg.ReduceOnly) && !reduceOnly {
		panic(ErrCloseOnly)
	}

	normSide := types.NormalizeSide(side)
	normType := types.NormalizeOrderType(orderType)
	if normSide == "" || normType == "" || sizeDeltaUSD == 0 || acceptablePrice == 0 {
		panic(ErrInvalidOrder)
	}
	if normType != types.OrderMarket && triggerPrice == 0 {
		panic(ErrInvalidOrder)
	}

	trader := cur.Previous().Address()
	posKey := types.PositionKey(trader, marketID, normSide)

	var normDenom string
	if reduceOnly {
		pRaw, exists := positions.Get(posKey)
		if !exists {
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
	} else {
		normDenom = types.NormalizeCollateral(collateralDenom)
		if normDenom == "" || collateralDelta == 0 || sizeDeltaUSD < rec.cfg.MinOrderSizeUSD {
			panic(ErrInvalidOrder)
		}
		if pRaw, exists := positions.Get(posKey); exists {
			pos := pRaw.(*types.Position)
			if pos.CollateralDenom != normDenom {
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
	pendingExecFeesUgnot += execFeeUgnot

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
		"commit_height", strconv.FormatInt(height, 10),
		"commit_time", strconv.FormatInt(now, 10),
	)
	return id
}

// CancelOrder cancels an order, strictly blocking MARKET cancels before MaxSettleWindowSec (anti-free-option).
func CancelOrder(cur realm, orderID uint64) {
	key := types.OrderKey(orderID)
	raw, ok := orders.Get(key)
	if !ok {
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
	if caller == ord.Trader {
		feeRecipient = ord.Trader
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

func totalReservedAcrossMarkets() uint64 {
	var total uint64
	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		total += rec.state.LongSizeUSD + rec.state.ShortSizeUSD
	}
	return total
}

func checkTriggerCondition(ord *types.Order, markPrice uint64) bool {
	switch ord.OrderType {
	case types.OrderMarket:
		return true
	case types.OrderLimit:
		if ord.Side == types.SideLong {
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

func settleOrderWithPrices(
	cur realm,
	ord *types.Order,
	keeper address,
	feedPD types_v2.PriceData,
	gnotPriceUSD uint64,
	now int64,
	height int64,
) bool {
	rec, ok := getMarket(ord.MarketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if paused || rec.cfg.Paused {
		panic(ErrPaused)
	}

	if ord.OrderType == types.OrderMarket {
		if height < ord.CommitHeight+rec.cfg.MinDelayBlocks {
			panic(ErrTooEarly)
		}
		if now > ord.CommitTime+rec.cfg.MaxSettleWindowSec {
			panic(ErrOrderExpired)
		}
		if feedPD.Timestamp <= ord.CommitTime {
			panic(ErrTooEarly)
		}
		if rec.cfg.MaxTickOffsetSec > 0 && feedPD.Timestamp > ord.CommitTime+rec.cfg.MaxTickOffsetSec {
			panic(ErrOrderExpired)
		}
	} else {
		if ord.ExpireTime > 0 && now > ord.ExpireTime {
			panic(ErrOrderExpired)
		}
		if !checkTriggerCondition(ord, feedPD.Price) {
			panic(ErrTriggerNotMet)
		}
	}

	accrueMarket(rec, now)
	posKey := types.PositionKey(ord.Trader, ord.MarketID, ord.Side)
	isLong := ord.Side == types.SideLong

	if !ord.ReduceOnly {
		if closeOnly || rec.cfg.ReduceOnly {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "close_only")
				return false
			}
			panic(ErrCloseOnly)
		}

		execPrice, _, ok := math.ExecutionPrice(
			feedPD.Price,
			rec.state.LongSizeUSD,
			rec.state.ShortSizeUSD,
			ord.SizeDeltaUSD,
			isLong,
			true,
			rec.cfg.SkewScaleUSD,
		)
		if !ok || execPrice == 0 {
			panic(ErrMathOverflow)
		}

		// Directional slippage protection
		if (isLong && execPrice > ord.AcceptablePrice) || (!isLong && execPrice < ord.AcceptablePrice) {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "slippage")
				return false
			}
			panic(ErrSlippage)
		}

		// OI cap check
		if isLong && rec.cfg.MaxLongOIUSD > 0 && rec.state.LongSizeUSD+ord.SizeDeltaUSD > rec.cfg.MaxLongOIUSD {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "max_oi")
				return false
			}
			panic(ErrOICapExceeded)
		}
		if !isLong && rec.cfg.MaxShortOIUSD > 0 && rec.state.ShortSizeUSD+ord.SizeDeltaUSD > rec.cfg.MaxShortOIUSD {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "max_oi")
				return false
			}
			panic(ErrOICapExceeded)
		}

		// Pool utilization check (approximated conservatively against current LP pool)
		poolUSD, _ := fp.Tokens6ToUsd8(lp_vault.LPPoolAusdc())
		newReserved := totalReservedAcrossMarkets() + ord.SizeDeltaUSD
		lhs := types_v2.Mul64(newReserved, fp.BpsScale)
		rhs := types_v2.Mul64(poolUSD, lp_vault.MaxUtilizationBps())
		if lhs.Cmp(rhs) > 0 {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "max_utilization")
				return false
			}
			panic(ErrUtilCapExceeded)
		}

		// Compute base delta & open fee
		deltaBase, ok := fp.MulDiv64Floor(ord.SizeDeltaUSD, fp.PriceScale, execPrice)
		if !ok || deltaBase == 0 {
			panic(ErrMathOverflow)
		}
		openFeeUSD, ok := fp.MulDiv64Ceil(ord.SizeDeltaUSD, rec.cfg.TakerFeeBps, fp.BpsScale)
		if !ok {
			panic(ErrMathOverflow)
		}

		var existingPos *types.Position
		var accruedDebtUSD uint64
		var fundingCreditUSD uint64

		if pRaw, exists := positions.Get(posKey); exists {
			existingPos = pRaw.(*types.Position)
			var fundOwed types_v2.I128
			var borrowOwed uint64
			if isLong {
				fundOwed, ok = math.FundingOwedUSD(existingPos.SizeBase, rec.state.CumFundingLong, existingPos.EntryFundingCum)
				if !ok {
					panic(ErrMathOverflow)
				}
				borrowOwed, ok = math.BorrowOwedUSD(existingPos.SizeUSD, rec.state.CumBorrowLong, existingPos.EntryBorrowCum)
				if !ok {
					panic(ErrMathOverflow)
				}
			} else {
				fundOwed, ok = math.FundingOwedUSD(existingPos.SizeBase, rec.state.CumFundingShort, existingPos.EntryFundingCum)
				if !ok {
					panic(ErrMathOverflow)
				}
				borrowOwed, ok = math.BorrowOwedUSD(existingPos.SizeUSD, rec.state.CumBorrowShort, existingPos.EntryBorrowCum)
				if !ok {
					panic(ErrMathOverflow)
				}
			}
			accruedDebtUSD = borrowOwed
			if fundOwed.IsPos() {
				if fundOwed.Mag.Hi != 0 {
					panic(ErrMathOverflow)
				}
				accruedDebtUSD += fundOwed.Mag.Lo
			} else if fundOwed.IsNeg() {
				if fundOwed.Mag.Hi != 0 {
					panic(ErrMathOverflow)
				}
				fundingCreditUSD = fundOwed.Mag.Lo
			}
		}

		totalFeeUSD := openFeeUSD + accruedDebtUSD
		feeTokens, ok := math.UsdToCollateralCeil(ord.CollateralDenom, totalFeeUSD, gnotPriceUSD)
		if !ok {
			panic(ErrMathOverflow)
		}

		var prevColl uint64
		if existingPos != nil {
			prevColl = existingPos.CollateralAmt
		}
		if prevColl+ord.CollateralDelta <= feeTokens {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "insufficient_margin")
				return false
			}
			panic(ErrLeverageExceeded)
		}
		newColl := prevColl + ord.CollateralDelta - feeTokens

		var newSizeUSD, newSizeBase uint64
		if existingPos != nil {
			newSizeUSD = existingPos.SizeUSD + ord.SizeDeltaUSD
			newSizeBase = existingPos.SizeBase + deltaBase
		} else {
			newSizeUSD = ord.SizeDeltaUSD
			newSizeBase = deltaBase
		}
		newEntryPrice, ok := fp.MulDiv64Floor(newSizeUSD, fp.PriceScale, newSizeBase)
		if !ok || newEntryPrice == 0 {
			panic(ErrMathOverflow)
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
				return false
			}
			panic(ErrLeverageExceeded)
		}

		var candidatePos types.Position
		if isLong {
			candidatePos = types.Position{
				Trader:           ord.Trader,
				MarketID:         ord.MarketID,
				Side:             ord.Side,
				CollateralDenom:  ord.CollateralDenom,
				CollateralAmt:    newColl,
				SizeUSD:          newSizeUSD,
				SizeBase:         newSizeBase,
				EntryPrice:       newEntryPrice,
				EntryFundingCum:  rec.state.CumFundingLong,
				EntryBorrowCum:   rec.state.CumBorrowLong,
				LastUpdatedTime:  now,
				LastUpdatedBlock: height,
			}
		} else {
			candidatePos = types.Position{
				Trader:           ord.Trader,
				MarketID:         ord.MarketID,
				Side:             ord.Side,
				CollateralDenom:  ord.CollateralDenom,
				CollateralAmt:    newColl,
				SizeUSD:          newSizeUSD,
				SizeBase:         newSizeBase,
				EntryPrice:       newEntryPrice,
				EntryFundingCum:  rec.state.CumFundingShort,
				EntryBorrowCum:   rec.state.CumBorrowShort,
				LastUpdatedTime:  now,
				LastUpdatedBlock: height,
			}
		}
		eval, ok := math.EvaluatePosition(candidatePos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, lp_vault.UgnotFactorBps())
		if !ok || eval.Liquidatable {
			if ord.OrderType == types.OrderMarket {
				autoCancelOrder(cur, ord, keeper, "unhealthy_post_open")
				return false
			}
			panic(ErrLeverageExceeded)
		}

		// Commit vault & state updates
		lp_vault.PromotePendingToMargin(cross(cur), ord.CollateralDenom, ord.CollateralDelta)
		if feeTokens > 0 {
			if ord.CollateralDenom == types.CollateralAUSDC {
				lp_vault.ChargeFeeAusdc(cross(cur), true, feeTokens)
			} else {
				lp_vault.ChargeFeeUgnot(cross(cur), feeTokens)
			}
		}
		if fundingCreditUSD > 0 {
			// Pay positive funding credit earned by existing position prior to merge.
			lp_vault.SettlePnLAusdc(cross(cur), ord.Trader, 0, types_v2.I128FromUint64(fundingCreditUSD), false, 0, "")
		}

		positions.Set(posKey, &candidatePos)
		if isLong {
			rec.state.LongSizeUSD += ord.SizeDeltaUSD
			rec.state.LongSizeBase += deltaBase
		} else {
			rec.state.ShortSizeUSD += ord.SizeDeltaUSD
			rec.state.ShortSizeBase += deltaBase
		}

		orders.Remove(types.OrderKey(ord.OrderID))
		pushTrade(types.TradeRecord{
			OrderID:     ord.OrderID,
			Trader:      ord.Trader,
			MarketID:    ord.MarketID,
			Side:        ord.Side,
			OrderType:   ord.OrderType,
			ReduceOnly:  false,
			SizeUSD:     ord.SizeDeltaUSD,
			ExecPrice:   execPrice,
			FeeUSD:      openFeeUSD,
			RealizedPnL: types_v2.I128Zero(),
			Timestamp:   now,
			BlockHeight: height,
		})
		if ord.ExecFeeUgnot > 0 {
			pendingExecFeesUgnot -= ord.ExecFeeUgnot
			sendUgnot(cur, keeper, ord.ExecFeeUgnot)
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
			"realized_pnl", "0",
		)
		chain.Emit("PositionUpdated", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "size_usd", strconv.FormatUint(newSizeUSD, 10))
		return true
	}

	// --- ReduceOnly / Close Flow ---
	pRaw, exists := positions.Get(posKey)
	if !exists {
		autoCancelOrder(cur, ord, keeper, "position_missing")
		return false
	}
	pos := pRaw.(*types.Position)

	closeUSD := ord.SizeDeltaUSD
	isFullClose := false
	var closeBase uint64
	var marginToRelease uint64
	var remColl, remSize, remBase uint64

	if closeUSD >= pos.SizeUSD {
		closeUSD = pos.SizeUSD
		closeBase = pos.SizeBase
		marginToRelease = pos.CollateralAmt
		isFullClose = true
	} else {
		var ok bool
		closeBase, ok = fp.MulDiv64Floor(pos.SizeBase, closeUSD, pos.SizeUSD)
		if !ok || closeBase == 0 || closeBase >= pos.SizeBase {
			closeUSD = pos.SizeUSD
			closeBase = pos.SizeBase
			marginToRelease = pos.CollateralAmt
			isFullClose = true
		} else {
			marginToRelease, ok = fp.MulDiv64Floor(pos.CollateralAmt, closeUSD, pos.SizeUSD)
			if !ok {
				panic(ErrMathOverflow)
			}
			remColl = pos.CollateralAmt - marginToRelease
			remSize = pos.SizeUSD - closeUSD
			remBase = pos.SizeBase - closeBase
			remCollUSD, _ := math.CollateralValueUSD(pos.CollateralDenom, remColl, gnotPriceUSD, lp_vault.UgnotFactorBps())
			remInit, _ := fp.MulDiv64Ceil(remSize, fp.BpsScale, rec.cfg.MaxLeverageBps)
			if remColl == 0 || remCollUSD < remInit {
				closeUSD = pos.SizeUSD
				closeBase = pos.SizeBase
				marginToRelease = pos.CollateralAmt
				isFullClose = true
			}
		}
	}

	execPrice, _, ok := math.ExecutionPrice(
		feedPD.Price,
		rec.state.LongSizeUSD,
		rec.state.ShortSizeUSD,
		closeUSD,
		isLong,
		false,
		rec.cfg.SkewScaleUSD,
	)
	if !ok || execPrice == 0 {
		panic(ErrMathOverflow)
	}

	// Directional slippage on close: closing LONG is selling (>= acceptable), closing SHORT is buying (<= acceptable)
	if (isLong && execPrice < ord.AcceptablePrice) || (!isLong && execPrice > ord.AcceptablePrice) {
		if ord.OrderType == types.OrderMarket {
			autoCancelOrder(cur, ord, keeper, "slippage")
			return false
		}
		panic(ErrSlippage)
	}

	grossPnL, ok := math.PositionPnLUSD(pos.Side, closeUSD, closeBase, execPrice)
	if !ok {
		panic(ErrMathOverflow)
	}
	var fundOwed types_v2.I128
	var borrowOwed uint64
	if isLong {
		fundOwed, ok = math.FundingOwedUSD(pos.SizeBase, rec.state.CumFundingLong, pos.EntryFundingCum)
		if !ok {
			panic(ErrMathOverflow)
		}
		borrowOwed, ok = math.BorrowOwedUSD(pos.SizeUSD, rec.state.CumBorrowLong, pos.EntryBorrowCum)
		if !ok {
			panic(ErrMathOverflow)
		}
	} else {
		fundOwed, ok = math.FundingOwedUSD(pos.SizeBase, rec.state.CumFundingShort, pos.EntryFundingCum)
		if !ok {
			panic(ErrMathOverflow)
		}
		borrowOwed, ok = math.BorrowOwedUSD(pos.SizeUSD, rec.state.CumBorrowShort, pos.EntryBorrowCum)
		if !ok {
			panic(ErrMathOverflow)
		}
	}

	closeNotional, ok := fp.MulDiv64Ceil(closeBase, execPrice, fp.PriceScale)
	if !ok {
		panic(ErrMathOverflow)
	}
	closeFeeUSD, ok := fp.MulDiv64Ceil(closeNotional, rec.cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		panic(ErrMathOverflow)
	}

	// netPnL = grossPnL - fundOwed - borrowOwed - closeFeeUSD
	netPnL, ok := grossPnL.Sub(fundOwed)
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok = netPnL.Sub(types_v2.I128FromUint64(borrowOwed))
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok = netPnL.Sub(types_v2.I128FromUint64(closeFeeUSD))
	if !ok {
		panic(ErrMathOverflow)
	}

	if !isFullClose {
		pos.CollateralAmt = remColl
		pos.SizeUSD = remSize
		pos.SizeBase = remBase
		if isLong {
			pos.EntryFundingCum = rec.state.CumFundingLong
			pos.EntryBorrowCum = rec.state.CumBorrowLong
		} else {
			pos.EntryFundingCum = rec.state.CumFundingShort
			pos.EntryBorrowCum = rec.state.CumBorrowShort
		}
		pos.LastUpdatedTime = now
		pos.LastUpdatedBlock = height
	}

	if pos.CollateralDenom == types.CollateralAUSDC {
		lp_vault.SettlePnLAusdc(cross(cur), pos.Trader, marginToRelease, netPnL, false, 0, "")
	} else {
		lp_vault.SettlePnLUgnot(cross(cur), pos.Trader, marginToRelease, netPnL, gnotPriceUSD, false, 0, "")
	}

	if isLong {
		rec.state.LongSizeUSD -= closeUSD
		rec.state.LongSizeBase -= closeBase
	} else {
		rec.state.ShortSizeUSD -= closeUSD
		rec.state.ShortSizeBase -= closeBase
	}

	if isFullClose {
		positions.Remove(posKey)
		chain.Emit("PositionClosed", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "realized_pnl", netPnL.String())
	} else {
		chain.Emit("PositionUpdated", "trader", ord.Trader.String(), "market_id", ord.MarketID, "side", ord.Side, "size_usd", strconv.FormatUint(pos.SizeUSD, 10))
	}

	orders.Remove(types.OrderKey(ord.OrderID))
	pushTrade(types.TradeRecord{
		OrderID:     ord.OrderID,
		Trader:      ord.Trader,
		MarketID:    ord.MarketID,
		Side:        ord.Side,
		OrderType:   ord.OrderType,
		ReduceOnly:  true,
		SizeUSD:     closeUSD,
		ExecPrice:   execPrice,
		FeeUSD:      closeFeeUSD,
		RealizedPnL: netPnL,
		Timestamp:   now,
		BlockHeight: height,
	})
	if ord.ExecFeeUgnot > 0 {
		pendingExecFeesUgnot -= ord.ExecFeeUgnot
		sendUgnot(cur, keeper, ord.ExecFeeUgnot)
	}
	chain.Emit(
		"OrderExecuted",
		"order_id", strconv.FormatUint(ord.OrderID, 10),
		"trader", ord.Trader.String(),
		"market_id", ord.MarketID,
		"side", ord.Side,
		"reduce_only", "true",
		"size_usd", strconv.FormatUint(closeUSD, 10),
		"exec_price", strconv.FormatUint(execPrice, 10),
		"fee_usd", strconv.FormatUint(closeFeeUSD, 10),
		"realized_pnl", netPnL.String(),
	)
	return true
}

func fetchPricesForOrder(cur realm, rec *marketRecord, ord *types.Order, packedFeedObs, packedGnotObs string) (types_v2.PriceData, uint64) {
	var minTs, maxTs int64
	if ord.OrderType == types.OrderMarket {
		minTs = ord.CommitTime + 1
		if rec.cfg.MaxTickOffsetSec > 0 {
			maxTs = ord.CommitTime + rec.cfg.MaxTickOffsetSec
		}
	}
	feedPD := oracle_adapter.VerifyAndFetch(cross(cur), rec.cfg.FeedID, packedFeedObs, minTs, maxTs, 0)
	var gnotPrice uint64
	if ord.CollateralDenom == types.CollateralUGNOT {
		if rec.cfg.FeedID == "GNOT/USD" {
			gnotPrice = feedPD.Price
		} else {
			gnotPD := oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0)
			gnotPrice = gnotPD.Price
		}
	}
	return feedPD, gnotPrice
}

func ExecuteOrder(cur realm, orderID uint64, packedFeedObs, packedGnotObs string) bool {
	raw, ok := orders.Get(types.OrderKey(orderID))
	if !ok {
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

// ExecuteOrderBatch settles up to MaxBatchSize pending orders sharing feedID with a single oracle verification.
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

	// Find tightest Market minTs across included ready orders (if any) so VerifyAndFetch passes causality.
	var minTs int64
	var anyUgnot bool
	parsed := make([]*types.Order, 0, len(parts))

	for _, rawID := range parts {
		idStr := strings.TrimSpace(rawID)
		if idStr == "" {
			continue
		}
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			continue
		}
		v, ok := orders.Get(types.OrderKey(id))
		if !ok {
			continue
		}
		ord := v.(*types.Order)
		rec, mOk := getMarket(ord.MarketID)
		if !mOk || rec.cfg.FeedID != feedID || paused || rec.cfg.Paused {
			continue
		}
		if ord.OrderType == types.OrderMarket {
			if height < ord.CommitHeight+rec.cfg.MinDelayBlocks || now > ord.CommitTime+rec.cfg.MaxSettleWindowSec {
				continue
			}
			if ord.CommitTime+1 > minTs {
				minTs = ord.CommitTime + 1
			}
		}
		if ord.CollateralDenom == types.CollateralUGNOT {
			anyUgnot = true
		}
		parsed = append(parsed, ord)
	}
	if len(parsed) == 0 {
		return 0, len(parts)
	}

	feedPD := oracle_adapter.VerifyAndFetch(cross(cur), feedID, packedFeedObs, minTs, 0, 0)
	var gnotPrice uint64
	if anyUgnot {
		if feedID == "GNOT/USD" {
			gnotPrice = feedPD.Price
		} else {
			gnotPD := oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0)
			gnotPrice = gnotPD.Price
		}
	}

	executed := 0
	skipped := 0
	for _, ord := range parsed {
		rec, _ := getMarket(ord.MarketID)
		if ord.OrderType == types.OrderMarket {
			if feedPD.Timestamp <= ord.CommitTime || (rec.cfg.MaxTickOffsetSec > 0 && feedPD.Timestamp > ord.CommitTime+rec.cfg.MaxTickOffsetSec) {
				skipped++
				continue
			}
		} else if !checkTriggerCondition(ord, feedPD.Price) {
			skipped++
			continue
		}
		if settleOrderWithPrices(cur, ord, keeper, feedPD, gnotPrice, now, height) {
			executed++
		} else {
			skipped++
		}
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
	pRaw, ok := positions.Get(posKey)
	if !ok {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)

	if pos.CollateralDenom == types.CollateralAUSDC {
		if amount == 0 {
			panic(ErrInvalidOrder)
		}
		lp_vault.AddMarginAusdc(cross(cur), trader, amount)
		pos.CollateralAmt += amount
	} else {
		sent := unsafe.OriginSend().AmountOf("ugnot")
		if sent <= 0 {
			panic(ErrInvalidOrder)
		}
		amt := uint64(sent)
		sendUgnot(cur, vaultAddr, amt)
		lp_vault.RecordMarginUgnot(cross(cur), amt)
		pos.CollateralAmt += amt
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
	trader := cur.Previous().Address()
	posKey := types.PositionKey(trader, marketID, normSide)
	pRaw, exists := positions.Get(posKey)
	if !exists {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)
	if amount >= pos.CollateralAmt {
		panic(ErrLeverageExceeded)
	}

	now := time.Now().Unix()
	accrueMarket(rec, now)
	feedPD := oracle_adapter.VerifyAndFetch(cross(cur), rec.cfg.FeedID, packedFeedObs, 0, 0, 0)
	var gnotPrice uint64
	if pos.CollateralDenom == types.CollateralUGNOT {
		if rec.cfg.FeedID == "GNOT/USD" {
			gnotPrice = feedPD.Price
		} else {
			gnotPrice = oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0).Price
		}
	}

	candidate := *pos
	candidate.CollateralAmt -= amount
	eval, ok := math.EvaluatePosition(candidate, rec.state, rec.cfg, feedPD.Price, gnotPrice, lp_vault.UgnotFactorBps())
	if !ok || eval.Liquidatable || eval.CollateralUSD < eval.InitMarginUSD || eval.EquityUSD.IsNeg() || eval.EquityUSD.Mag.Hi != 0 || eval.EquityUSD.Mag.Lo < eval.InitMarginUSD {
		panic(ErrLeverageExceeded)
	}

	pos.CollateralAmt = candidate.CollateralAmt
	pos.LastUpdatedTime = now
	pos.LastUpdatedBlock = runtime.ChainHeight()
	lp_vault.ReleaseMargin(cross(cur), trader, pos.CollateralDenom, amount)
	chain.Emit("MarginRemoved", "trader", trader.String(), "market_id", marketID, "side", normSide, "collateral_amt", strconv.FormatUint(pos.CollateralAmt, 10))
}

func liquidateSingle(cur realm, rec *marketRecord, pos *types.Position, keeper address, feedPD types_v2.PriceData, gnotPriceUSD uint64, now, height int64) bool {
	eval, ok := math.EvaluatePosition(*pos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, lp_vault.UgnotFactorBps())
	if !ok || !eval.Liquidatable {
		return false
	}

	netPnL, ok := eval.UnrealizedPnL.Sub(eval.FundingOwed)
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok = netPnL.Sub(types_v2.I128FromUint64(eval.BorrowOwed))
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok = netPnL.Sub(types_v2.I128FromUint64(eval.CloseFeeUSD))
	if !ok {
		panic(ErrMathOverflow)
	}

	liqBonusUSD, ok := fp.MulDiv64Ceil(pos.SizeUSD, rec.cfg.LiqBonusBps, fp.BpsScale)
	if !ok {
		panic(ErrMathOverflow)
	}

	var badDebtAusdc uint64
	if pos.CollateralDenom == types.CollateralAUSDC {
		bonusAusdc, _ := fp.Usd8ToTokens6Ceil(liqBonusUSD)
		badDebtAusdc = lp_vault.SettlePnLAusdc(cross(cur), pos.Trader, pos.CollateralAmt, netPnL, true, bonusAusdc, keeper)
	} else {
		bonusUgnot, _ := math.UsdToCollateralCeil(types.CollateralUGNOT, liqBonusUSD, gnotPriceUSD)
		_, badDebtAusdc = lp_vault.SettlePnLUgnot(cross(cur), pos.Trader, pos.CollateralAmt, netPnL, gnotPriceUSD, true, bonusUgnot, keeper)
	}

	if pos.Side == types.SideLong {
		rec.state.LongSizeUSD -= pos.SizeUSD
		rec.state.LongSizeBase -= pos.SizeBase
	} else {
		rec.state.ShortSizeUSD -= pos.SizeUSD
		rec.state.ShortSizeBase -= pos.SizeBase
	}

	positions.Remove(types.PositionKey(pos.Trader, pos.MarketID, pos.Side))
	pushTrade(types.TradeRecord{
		OrderID:     0,
		Trader:      pos.Trader,
		MarketID:    pos.MarketID,
		Side:        pos.Side,
		OrderType:   "LIQ",
		ReduceOnly:  true,
		SizeUSD:     pos.SizeUSD,
		ExecPrice:   feedPD.Price,
		FeeUSD:      eval.CloseFeeUSD + liqBonusUSD,
		RealizedPnL: netPnL,
		Timestamp:   now,
		BlockHeight: height,
	})
	chain.Emit(
		"PositionLiquidated",
		"trader", pos.Trader.String(),
		"market_id", pos.MarketID,
		"side", pos.Side,
		"liquidator", keeper.String(),
		"mark_price", strconv.FormatUint(feedPD.Price, 10),
		"bad_debt_ausdc", strconv.FormatUint(badDebtAusdc, 10),
	)
	return true
}

func Liquidate(cur realm, trader address, marketID, side, packedFeedObs, packedGnotObs string) {
	normSide := types.NormalizeSide(side)
	if !trader.IsValid() || normSide == "" {
		panic(ErrInvalidOrder)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	pRaw, exists := positions.Get(types.PositionKey(trader, marketID, normSide))
	if !exists {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)

	now := time.Now().Unix()
	accrueMarket(rec, now)
	feedPD := oracle_adapter.VerifyAndFetch(cross(cur), rec.cfg.FeedID, packedFeedObs, 0, 0, 0)
	var gnotPrice uint64
	if pos.CollateralDenom == types.CollateralUGNOT {
		if rec.cfg.FeedID == "GNOT/USD" {
			gnotPrice = feedPD.Price
		} else {
			gnotPrice = oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0).Price
		}
	}

	if !liquidateSingle(cur, rec, pos, cur.Previous().Address(), feedPD, gnotPrice, now, runtime.ChainHeight()) {
		panic(ErrNotLiquidatable)
	}
}

// LiquidateBatch liquidates multiple positions on marketID (`trader:SIDE,...`) with one oracle verification.
func LiquidateBatch(cur realm, marketID, specsCSV, packedFeedObs, packedGnotObs string) int {
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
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
	feedPD := oracle_adapter.VerifyAndFetch(cross(cur), rec.cfg.FeedID, packedFeedObs, 0, 0, 0)

	var gnotPrice uint64
	gnotFetched := false
	if rec.cfg.FeedID == "GNOT/USD" {
		gnotPrice = feedPD.Price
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
		pRaw, exists := positions.Get(types.PositionKey(tr, marketID, sd))
		if !exists {
			continue
		}
		pos := pRaw.(*types.Position)
		if pos.CollateralDenom == types.CollateralUGNOT && !gnotFetched {
			gnotPrice = oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0).Price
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

	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		if rec.state.LongSizeUSD == 0 && rec.state.ShortSizeUSD == 0 {
			continue
		}
		accrueMarket(rec, now)
		totalReserved += rec.state.LongSizeUSD + rec.state.ShortSizeUSD

		pd, already := verifiedFeeds[rec.cfg.FeedID]
		if !already {
			packed, found := batchMap[rec.cfg.FeedID]
			if !found || packed == "" {
				panic(ErrMissingPriceFeed)
			}
			pd = oracle_adapter.VerifyAndFetch(cross(cur), rec.cfg.FeedID, packed, 0, 0, 0)
			verifiedFeeds[rec.cfg.FeedID] = pd
		}

		mktUPnL, ok := math.MarketNetTraderUPnLUSD(rec.state, pd.Price)
		if !ok {
			panic(ErrMathOverflow)
		}
		netUPnL, ok = netUPnL.Add(mktUPnL)
		if !ok {
			panic(ErrMathOverflow)
		}
	}
	return netUPnL, totalReserved
}

func DepositLP(cur realm, amountAusdc uint64, packedBatchObs string) uint64 {
	if paused || closeOnly {
		panic(ErrPaused)
	}
	netUPnL, _ := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	return lp_vault.MintLP(cross(cur), cur.Previous().Address(), amountAusdc, netUPnL)
}

func WithdrawLP(cur realm, sharesAlp, minOutAusdc uint64, packedBatchObs string) uint64 {
	if paused {
		panic(ErrPaused)
	}
	netUPnL, totalReserved := computeAggregatePoolMetrics(cur, packedBatchObs, time.Now().Unix())
	return lp_vault.BurnLP(cross(cur), cur.Previous().Address(), sharesAlp, minOutAusdc, netUPnL, totalReserved)
}

// ComputeLiveSolvencyJSON calculates live vault solvency (including O(1) open trader uPnL) for PoR attestations.
func ComputeLiveSolvencyJSON(cur realm, packedBatchObs string) string {
	now := time.Now().Unix()
	netUPnL, _ := computeAggregatePoolMetrics(cur, packedBatchObs, now)
	batchMap := parseBatchMap(packedBatchObs)
	var gnotPrice uint64
	if packed, ok := batchMap["GNOT/USD"]; ok && packed != "" {
		gnotPrice = oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packed, 0, 0, 0).Price
	} else if pd, ok := oracle_adapter.ReadLatestBestEffort("GNOT/USD"); ok && pd.Price > 0 {
		gnotPrice = pd.Price
	}
	snap := lp_vault.GetSolvencySnapshot(netUPnL, gnotPrice)
	var b strings.Builder
	types.WriteSolvencyJSON(&b, snap)
	return b.String()
}
