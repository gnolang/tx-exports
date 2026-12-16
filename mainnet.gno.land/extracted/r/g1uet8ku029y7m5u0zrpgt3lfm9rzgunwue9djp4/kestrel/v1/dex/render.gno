package dex

import (
	"strconv"
	"strings"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/orderbook"
	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
)

// Render serves a rich 100% on-chain gnoweb dashboard with live SVG depth charts.
// - "/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/v1/dex"          -> Exchange overview + markets table + flagship SVG depth chart
// - "/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/v1/dex:GNOT-kUSD" -> Dedicated market terminal with L2 book, SVG depth & recent fills
func Render(path string) string {
	clean := strings.TrimPrefix(path, "/")
	if clean != "" && markets.Has(clean) {
		return renderMarket(mustGetMarket(clean))
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Kestrel — On-Chain CLOB & Programmable Hook-Realm DEX\n\n")
	b.WriteString("Deterministic `O(log N)` Central Limit Order Book built natively on GnoVM AVL trees, zero-dust escrow vaults, and typed cross-realm Go `MarketHook` interfaces.\n\n")

	b.WriteString("## Live Markets\n\n")
	b.WriteString("| Market | Best Bid | Best Ask | Spread | TWAP | 24h Vol (Base) | Open Orders | Attached Hook |\n")
	b.WriteString("| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |\n")
	markets.Iterate("", "", func(_ string, val any) bool {
		m := val.(*Market)
		st := m.Book.Stats()
		hookLabel := "_None_"
		if m.Hook != nil {
			hookLabel = m.Hook.Name()
		}
		b.WriteString("| [**" + m.ID + "**](/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/v1/dex:" + m.ID + ") | " +
			tickmath.FormatFixed(st.BestBid, tickmath.PriceScale, 4) + " | " +
			tickmath.FormatFixed(st.BestAsk, tickmath.PriceScale, 4) + " | " +
			strconv.FormatInt(st.SpreadBps, 10) + " bps | " +
			tickmath.FormatFixed(st.TWAP, tickmath.PriceScale, 4) + " | " +
			tickmath.FormatFixed(st.VolumeBase, tickmath.PriceScale, 2) + " | " +
			strconv.Itoa(st.OpenOrders) + " | " +
			hookLabel + " |\n")
		return false
	})

	if raw := markets.Get("GNOT-kUSD"); raw != nil {
		m := raw.(*Market)
		bids, asks := m.Book.GetDepth(10)
		st := m.Book.Stats()
		b.WriteString("\n## Flagship Live Depth (`GNOT-kUSD`)\n\n")
		b.WriteString(orderbook.RenderDepthSVG(m.ID, bids, asks, st.MidPrice, st.SpreadBps))
		b.WriteString("\n")
	}

	b.WriteString("\n### Protocol Vault Fees Collected\n")
	b.WriteString("- `ugnot`: `" + tickmath.FormatFixed(ProtocolFeeBalance(NativeDenom), tickmath.PriceScale, 6) + "`\n")
	b.WriteString("- `kUSD`: `" + tickmath.FormatFixed(ProtocolFeeBalance("kUSD"), tickmath.PriceScale, 6) + "`\n")
	b.WriteString("- `kBTC`: `" + tickmath.FormatFixed(ProtocolFeeBalance("kBTC"), tickmath.PriceScale, 6) + "`\n")
	return b.String()
}

func renderMarket(m *Market) string {
	st := m.Book.Stats()
	bids, asks := m.Book.GetDepth(10)
	trades := m.Book.GetRecentTrades(10)

	var b strings.Builder
	b.WriteString("# Kestrel // " + m.ID + "\n\n")
	b.WriteString("[← Back to All Markets](/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/v1/dex)\n\n")

	b.WriteString(orderbook.RenderDepthSVG(m.ID, bids, asks, st.MidPrice, st.SpreadBps))
	b.WriteString("\n\n")

	b.WriteString("| Last Price | Mid Price | TWAP Oracle | Spread | Total Trades | Open Orders |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| **" + tickmath.FormatFixed(st.LastPrice, tickmath.PriceScale, 4) + "** | " +
		tickmath.FormatFixed(st.MidPrice, tickmath.PriceScale, 4) + " | " +
		tickmath.FormatFixed(st.TWAP, tickmath.PriceScale, 4) + " | " +
		strconv.FormatInt(st.SpreadBps, 10) + " bps | " +
		strconv.FormatUint(st.TradeCount, 10) + " | " +
		strconv.Itoa(st.OpenOrders) + " |\n\n")

	b.WriteString("## L2 Orderbook\n\n")
	b.WriteString("| Bid Orders | Bid Size | **Bid Price** | **Ask Price** | Ask Size | Ask Orders |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
	rows := len(bids)
	if len(asks) > rows {
		rows = len(asks)
	}
	if rows == 0 {
		b.WriteString("| - | - | _Empty_ | _Empty_ | - | - |\n")
	}
	for i := 0; i < rows; i++ {
		bOrd, bQty, bPx := "-", "-", "-"
		aPx, aQty, aOrd := "-", "-", "-"
		if i < len(bids) {
			bOrd = strconv.Itoa(bids[i].OrderCount)
			bQty = tickmath.FormatFixed(bids[i].TotalQty, tickmath.PriceScale, 3)
			bPx = "**" + tickmath.FormatFixed(bids[i].Price, tickmath.PriceScale, 4) + "**"
		}
		if i < len(asks) {
			aPx = "**" + tickmath.FormatFixed(asks[i].Price, tickmath.PriceScale, 4) + "**"
			aQty = tickmath.FormatFixed(asks[i].TotalQty, tickmath.PriceScale, 3)
			aOrd = strconv.Itoa(asks[i].OrderCount)
		}
		b.WriteString("| " + bOrd + " | " + bQty + " | " + bPx + " | " + aPx + " | " + aQty + " | " + aOrd + " |\n")
	}

	b.WriteString("\n## Recent Trades\n\n")
	if len(trades) == 0 {
		b.WriteString("_No trades executed yet._\n")
	} else {
		b.WriteString("| Trade # | Side | Price | Base Qty | Quote Qty | Block |\n")
		b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
		for _, tr := range trades {
			sideStr := "BUY"
			if tr.TakerSide == orderbook.SideAsk {
				sideStr = "SELL"
			}
			b.WriteString("| #" + strconv.FormatUint(tr.TradeID, 10) +
				" | " + sideStr +
				" | " + tickmath.FormatFixed(tr.Price, tickmath.PriceScale, 4) +
				" | " + tickmath.FormatFixed(tr.BaseQty, tickmath.PriceScale, 4) +
				" | " + tickmath.FormatFixed(tr.QuoteQty, tickmath.PriceScale, 4) +
				" | " + strconv.FormatInt(tr.BlockHeight, 10) + " |\n")
		}
	}
	return b.String()
}
