// Package loyaltyhook implements a stateful On-Chain Volume-Tier VIP Fee &
// Anti-Fat-Finger Hook Realm for Kestrel CLOB markets.
//
// Alongside r/kestrel/volhook, this realm proves Kestrel's multi-realm Go Hook
// composability: any external Gno realm can implement p/kestrel/hook.MarketHook
// and attach directly to a Kestrel market via dex.AttachHook over cross(cur).
package loyaltyhook

import (
	"strconv"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/hook"
	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/avl/v0"
)

const (
	// MaxBandBps blocks fat-finger limit orders >20% away from last traded price.
	MaxBandBps int64 = 2000

	// Cumulative quote volume thresholds (6-decimal scaled units, e.g. kUSD).
	SilverThreshold  int64 = 500_000_000    // $500
	GoldThreshold    int64 = 5_000_000_000  // $5,000
	DiamondThreshold int64 = 25_000_000_000 // $25,000

	// Fee schedule per VIP tier (in bps; negative = maker rebate).
	BronzeTakerBps  int64 = 10
	BronzeMakerBps  int64 = -1
	SilverTakerBps  int64 = 7
	SilverMakerBps  int64 = -2
	GoldTakerBps    int64 = 4
	GoldMakerBps    int64 = -4
	DiamondTakerBps int64 = 2
	DiamondMakerBps int64 = -6
)

type traderStats struct {
	addr         string
	totalQuote   int64
	makerQuote   int64
	takerQuote   int64
	fillsCount   uint64
	lastHeight   int64
}

type loyaltyHookImpl struct{}

var (
	traders       *avl.Tree // address string -> *traderStats
	totalTrades   uint64
	ordersChecked uint64
	ordersBlocked uint64
	instance      hook.MarketHook
)

func init() {
	traders = avl.NewTree()
	instance = &loyaltyHookImpl{}
}

// Hook returns the typed hook.MarketHook singleton to attach via dex.AttachHook.
func Hook() hook.MarketHook {
	return instance
}

// Name returns the display name of this hook realm.
func (h *loyaltyHookImpl) Name() string {
	return "LoyaltyVIP Volume-Tier Fee & Band Guard Hook (v1)"
}

// BeforeOrder checks the fat-finger price band and grants VIP maker/taker fees by volume tier.
func (h *loyaltyHookImpl) BeforeOrder(cur realm, ctx hook.HookContext) hook.HookDecision {
	ordersChecked++

	if ctx.LastPrice > 0 && ctx.Price > 0 && MaxBandBps > 0 {
		diff := ctx.Price - ctx.LastPrice
		if diff < 0 {
			diff = -diff
		}
		devBps := (diff * tickmath.BpsDenom) / ctx.LastPrice
		if devBps > MaxBandBps {
			ordersBlocked++
			return hook.HookDecision{
				Allow:       false,
				Reason:      "loyaltyhook: order price deviates >" + strconv.FormatInt(MaxBandBps/100, 10) + "% from last price",
				MakerFeeBps: hook.NoFeeOverride,
				TakerFeeBps: hook.NoFeeOverride,
			}
		}
	}

	vol := traderVolume(ctx.Trader.String())
	tier, mFee, tFee := tierForVolume(vol)
	return hook.HookDecision{
		Allow:       true,
		Reason:      tier,
		MakerFeeBps: mFee,
		TakerFeeBps: tFee,
	}
}

// AfterTrade credits cumulative quote volume to both maker and taker for automatic VIP upgrades.
func (h *loyaltyHookImpl) AfterTrade(cur realm, ctx hook.TradeContext) {
	totalTrades++
	if ctx.QuoteQty <= 0 {
		return
	}

	if ctx.Maker != "" {
		st := getOrCreateTrader(ctx.Maker.String())
		st.totalQuote += ctx.QuoteQty
		st.makerQuote += ctx.QuoteQty
		st.fillsCount++
		st.lastHeight = ctx.BlockHeight
	}
	if ctx.Taker != "" {
		st := getOrCreateTrader(ctx.Taker.String())
		st.totalQuote += ctx.QuoteQty
		st.takerQuote += ctx.QuoteQty
		st.fillsCount++
		st.lastHeight = ctx.BlockHeight
	}
}

// GetTraderTierJSON returns a trader's live VIP tier, volume, and fee schedule as JSON.
func GetTraderTierJSON(addr string) string {
	raw := traders.Get(addr)
	if raw == nil {
		tier, mFee, tFee := tierForVolume(0)
		return `{"address":"` + addr + `","tier":"` + tier + `","totalQuote":0,"makerQuote":0,"takerQuote":0,"fills":0,"makerFeeBps":` +
			strconv.FormatInt(mFee, 10) + `,"takerFeeBps":` + strconv.FormatInt(tFee, 10) + `}`
	}
	st := raw.(*traderStats)
	tier, mFee, tFee := tierForVolume(st.totalQuote)
	return `{"address":"` + st.addr +
		`","tier":"` + tier +
		`","totalQuote":` + strconv.FormatInt(st.totalQuote, 10) +
		`,"makerQuote":` + strconv.FormatInt(st.makerQuote, 10) +
		`,"takerQuote":` + strconv.FormatInt(st.takerQuote, 10) +
		`,"fills":` + strconv.FormatUint(st.fillsCount, 10) +
		`,"makerFeeBps":` + strconv.FormatInt(mFee, 10) +
		`,"takerFeeBps":` + strconv.FormatInt(tFee, 10) + `}`
}

// GetStatsJSON returns aggregate LoyaltyVIP hook telemetry as JSON.
func GetStatsJSON() string {
	return `{"hook":"LoyaltyVIP","traders":` + strconv.Itoa(traders.Size()) +
		`,"totalTrades":` + strconv.FormatUint(totalTrades, 10) +
		`,"ordersChecked":` + strconv.FormatUint(ordersChecked, 10) +
		`,"ordersBlocked":` + strconv.FormatUint(ordersBlocked, 10) +
		`,"maxBandBps":` + strconv.FormatInt(MaxBandBps, 10) + `}`
}

// Render displays the VIP tier schedule and live on-chain trader leaderboard in gnoweb.
func Render(_ string) string {
	out := "# Kestrel LoyaltyVIP Hook Realm\n\n"
	out += "Stateful cross-realm `hook.MarketHook` granting automatic on-chain VIP fee discounts & enhanced maker rebates based on cumulative filled volume.\n\n"
	out += "### VIP Fee Schedule\n"
	out += "| Tier | Cumulative Volume | Taker Fee | Maker Rebate |\n"
	out += "| :--- | :---: | :---: | :---: |\n"
	out += "| **BRONZE** | < 500 | 10 bps | -1 bps |\n"
	out += "| **SILVER** | >= 500 | 7 bps | -2 bps |\n"
	out += "| **GOLD** | >= 5,000 | 4 bps | -4 bps |\n"
	out += "| **DIAMOND** | >= 25,000 | 2 bps | -6 bps |\n\n"
	out += "Orders Checked: **" + strconv.FormatUint(ordersChecked, 10) +
		"** · Blocked (>20% band): **" + strconv.FormatUint(ordersBlocked, 10) +
		"** · Trades Tracked: **" + strconv.FormatUint(totalTrades, 10) + "**\n\n"

	out += "### Active VIP Traders\n"
	if traders.Size() == 0 {
		out += "_No fills recorded yet._\n"
		return out
	}
	out += "| Trader | Tier | Cumulative Quote | Maker / Taker | Fills |\n"
	out += "| :--- | :---: | :---: | :---: | :---: |\n"
	traders.Iterate("", "", func(key string, val any) bool {
		st := val.(*traderStats)
		tier, _, _ := tierForVolume(st.totalQuote)
		out += "| `" + shortAddr(st.addr) + "` | **" + tier + "** | " +
			tickmath.FormatFixed(st.totalQuote, tickmath.PriceScale, 2) + " | " +
			tickmath.FormatFixed(st.makerQuote, tickmath.PriceScale, 2) + " / " + tickmath.FormatFixed(st.takerQuote, tickmath.PriceScale, 2) + " | " +
			strconv.FormatUint(st.fillsCount, 10) + " |\n"
		return false
	})
	return out
}

func getOrCreateTrader(addr string) *traderStats {
	if raw := traders.Get(addr); raw != nil {
		return raw.(*traderStats)
	}
	st := &traderStats{addr: addr}
	traders.Set(addr, st)
	return st
}

func traderVolume(addr string) int64 {
	if raw := traders.Get(addr); raw != nil {
		return raw.(*traderStats).totalQuote
	}
	return 0
}

func tierForVolume(vol int64) (string, int64, int64) {
	if vol >= DiamondThreshold {
		return "DIAMOND", DiamondMakerBps, DiamondTakerBps
	}
	if vol >= GoldThreshold {
		return "GOLD", GoldMakerBps, GoldTakerBps
	}
	if vol >= SilverThreshold {
		return "SILVER", SilverMakerBps, SilverTakerBps
	}
	return "BRONZE", BronzeMakerBps, BronzeTakerBps
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-4:]
}
