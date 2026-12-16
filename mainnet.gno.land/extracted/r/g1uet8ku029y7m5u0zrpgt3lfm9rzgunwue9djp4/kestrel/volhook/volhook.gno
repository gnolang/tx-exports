// Package volhook implements an autonomous Volatility-Adaptive Dynamic-Fee &
// Circuit-Breaker Hook Realm for Kestrel CLOB markets.
//
// It demonstrates GnoVM's unique cross-realm typed Go interface composability:
// the DEX calls volhook.BeforeOrder and volhook.AfterTrade directly with typed
// Go structs across `cross(cur)` boundaries — zero ABI serialization.
package volhook

import (
	"strconv"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/hook"
	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/avl/v0"
)

const (
	// DefaultCircuitBreakerBps rejects limit orders >25% away from last traded price.
	DefaultCircuitBreakerBps int64 = 2500

	// Volatility regime thresholds (in basis points of EWMA trade-to-trade price move).
	CalmThresholdBps     int64 = 50  // < 0.50% -> Calm
	VolatileThresholdBps int64 = 150 // >= 1.50% -> Volatile

	// Dynamic fee schedule per volatility regime (in bps; negative = maker rebate).
	CalmTakerFeeBps     int64 = 5
	CalmMakerFeeBps     int64 = -2
	ActiveTakerFeeBps   int64 = 15
	ActiveMakerFeeBps   int64 = 0
	VolatileTakerFeeBps int64 = 35
	VolatileMakerFeeBps int64 = -5
)

type marketVolState struct {
	marketID      string
	lastPrice     int64
	ewmaVolBps    int64 // Exponentially weighted moving average of |dP|/P in bps (alpha = 25%)
	peakVolBps    int64
	tradesSeen    uint64
	ordersChecked uint64
	ordersBlocked uint64
	lastHeight    int64
}

type volHookImpl struct{}

var (
	states          *avl.Tree // marketID -> *marketVolState
	circuitBps      int64
	instance        hook.MarketHook
)

func init() {
	states = avl.NewTree()
	circuitBps = DefaultCircuitBreakerBps
	instance = &volHookImpl{}
}

// Hook returns the MarketHook interface implementation to attach to any Kestrel market.
func Hook() hook.MarketHook {
	return instance
}

// Name returns the display name of this hook realm.
func (h *volHookImpl) Name() string {
	return "VolGuard Dynamic-Fee & Circuit-Breaker Hook (v1)"
}

// BeforeOrder enforces a volatility circuit-breaker band and returns dynamic maker/taker fees.
func (h *volHookImpl) BeforeOrder(cur realm, ctx hook.HookContext) hook.HookDecision {
	st := getOrCreateState(ctx.MarketID)
	st.ordersChecked++

	// Circuit-breaker check on limit orders when a reference price exists.
	refPrice := ctx.LastPrice
	if refPrice == 0 {
		refPrice = st.lastPrice
	}
	if refPrice > 0 && ctx.Price > 0 && circuitBps > 0 {
		diff := ctx.Price - refPrice
		if diff < 0 {
			diff = -diff
		}
		devBps := (diff * tickmath.BpsDenom) / refPrice
		if devBps > circuitBps {
			st.ordersBlocked++
			return hook.HookDecision{
				Allow:       false,
				Reason:      "volhook: price deviates >" + strconv.FormatInt(circuitBps/100, 10) + "% from reference price",
				MakerFeeBps: hook.NoFeeOverride,
				TakerFeeBps: hook.NoFeeOverride,
			}
		}
	}

	makerFee, takerFee := feeTierForVol(st.ewmaVolBps)
	return hook.HookDecision{
		Allow:       true,
		Reason:      regimeName(st.ewmaVolBps),
		MakerFeeBps: makerFee,
		TakerFeeBps: takerFee,
	}
}

// AfterTrade updates the EWMA realized volatility estimator after each fill.
func (h *volHookImpl) AfterTrade(cur realm, ctx hook.TradeContext) {
	st := getOrCreateState(ctx.MarketID)
	st.tradesSeen++
	st.lastHeight = ctx.BlockHeight

	if st.lastPrice > 0 && ctx.Price > 0 {
		diff := ctx.Price - st.lastPrice
		if diff < 0 {
			diff = -diff
		}
		moveBps := (diff * tickmath.BpsDenom) / st.lastPrice
		// Integer EWMA with alpha = 0.25: new = (3*old + move) / 4
		st.ewmaVolBps = (3*st.ewmaVolBps + moveBps) / 4
		if st.ewmaVolBps > st.peakVolBps {
			st.peakVolBps = st.ewmaVolBps
		}
	}
	st.lastPrice = ctx.Price
}

// GetRegimeJSON returns the live volatility regime and dynamic fee schedule as JSON.
func GetRegimeJSON(marketID string) string {
	raw := states.Get(marketID)
	if raw == nil {
		return `{"marketId":"` + marketID + `","regime":"CALM","ewmaVolBps":0,"peakVolBps":0,"makerFeeBps":-2,"takerFeeBps":5,"circuitBreakerBps":` + strconv.FormatInt(circuitBps, 10) + `,"tradesSeen":0,"ordersChecked":0,"ordersBlocked":0}`
	}
	st := raw.(*marketVolState)
	mFee, tFee := feeTierForVol(st.ewmaVolBps)
	return `{"marketId":"` + st.marketID +
		`","regime":"` + regimeName(st.ewmaVolBps) +
		`","ewmaVolBps":` + strconv.FormatInt(st.ewmaVolBps, 10) +
		`,"peakVolBps":` + strconv.FormatInt(st.peakVolBps, 10) +
		`,"makerFeeBps":` + strconv.FormatInt(mFee, 10) +
		`,"takerFeeBps":` + strconv.FormatInt(tFee, 10) +
		`,"circuitBreakerBps":` + strconv.FormatInt(circuitBps, 10) +
		`,"tradesSeen":` + strconv.FormatUint(st.tradesSeen, 10) +
		`,"ordersChecked":` + strconv.FormatUint(st.ordersChecked, 10) +
		`,"ordersBlocked":` + strconv.FormatUint(st.ordersBlocked, 10) + `}`
}

// Render renders live VolGuard hook telemetry in gnoweb.
func Render(_ string) string {
	out := "# Kestrel VolGuard Hook Realm\n\n"
	out += "Autonomous cross-realm `hook.MarketHook` protecting Kestrel LPs from toxic volatility flow (LVR) while rebating passive makers.\n\n"
	out += "### Dynamic Fee Schedule\n"
	out += "| Regime | EWMA Volatility | Taker Fee | Maker Fee (Rebate) |\n"
	out += "| :--- | :---: | :---: | :---: |\n"
	out += "| **CALM** | < 50 bps | 5 bps | -2 bps (rebate) |\n"
	out += "| **ACTIVE** | 50 – 149 bps | 15 bps | 0 bps |\n"
	out += "| **VOLATILE** | >= 150 bps | 35 bps | -5 bps (rebate) |\n\n"
	out += "Circuit-Breaker Band: **" + strconv.FormatInt(circuitBps/100, 10) + "%** max deviation from last traded price.\n\n"
	out += "### Monitored Markets\n"
	if states.Size() == 0 {
		out += "_No orders observed yet._\n"
		return out
	}
	out += "| Market | Regime | EWMA Vol (bps) | Peak Vol (bps) | Taker / Maker | Trades | Blocked |\n"
	out += "| :--- | :---: | :---: | :---: | :---: | :---: | :---: |\n"
	states.Iterate("", "", func(_ string, val any) bool {
		st := val.(*marketVolState)
		mFee, tFee := feeTierForVol(st.ewmaVolBps)
		out += "| **" + st.marketID + "** | " + regimeName(st.ewmaVolBps) +
			" | " + strconv.FormatInt(st.ewmaVolBps, 10) +
			" | " + strconv.FormatInt(st.peakVolBps, 10) +
			" | " + strconv.FormatInt(tFee, 10) + " / " + strconv.FormatInt(mFee, 10) + " bps" +
			" | " + strconv.FormatUint(st.tradesSeen, 10) +
			" | " + strconv.FormatUint(st.ordersBlocked, 10) + " |\n"
		return false
	})
	return out
}

func getOrCreateState(marketID string) *marketVolState {
	if raw := states.Get(marketID); raw != nil {
		return raw.(*marketVolState)
	}
	st := &marketVolState{marketID: marketID}
	states.Set(marketID, st)
	return st
}

func feeTierForVol(volBps int64) (makerBps, takerBps int64) {
	if volBps >= VolatileThresholdBps {
		return VolatileMakerFeeBps, VolatileTakerFeeBps
	}
	if volBps >= CalmThresholdBps {
		return ActiveMakerFeeBps, ActiveTakerFeeBps
	}
	return CalmMakerFeeBps, CalmTakerFeeBps
}

func regimeName(volBps int64) string {
	if volBps >= VolatileThresholdBps {
		return "VOLATILE"
	}
	if volBps >= CalmThresholdBps {
		return "ACTIVE"
	}
	return "CALM"
}
