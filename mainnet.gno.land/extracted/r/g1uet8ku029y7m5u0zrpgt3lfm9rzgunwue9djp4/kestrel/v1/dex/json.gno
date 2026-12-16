package dex

import (
	"strconv"
	"strings"
)

// GetMarketsJSON returns all listed Kestrel markets with live stats, TWAP, and hook metadata as JSON.
func GetMarketsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	markets.Iterate("", "", func(_ string, val any) bool {
		m := val.(*Market)
		st := m.Book.Stats()
		if !first {
			b.WriteString(",")
		}
		first = false
		hookName := ""
		if m.Hook != nil {
			hookName = m.Hook.Name()
		}
		b.WriteString(`{"id":"` + m.ID +
			`","baseAsset":"` + m.BaseAsset +
			`","quoteAsset":"` + m.QuoteAsset +
			`","tickSize":` + strconv.FormatInt(m.Book.TickSize, 10) +
			`,"minQty":` + strconv.FormatInt(m.Book.MinQty, 10) +
			`,"makerFeeBps":` + strconv.FormatInt(m.MakerFeeBps, 10) +
			`,"takerFeeBps":` + strconv.FormatInt(m.TakerFeeBps, 10) +
			`,"hookName":"` + hookName +
			`","bestBid":` + strconv.FormatInt(st.BestBid, 10) +
			`,"bestAsk":` + strconv.FormatInt(st.BestAsk, 10) +
			`,"midPrice":` + strconv.FormatInt(st.MidPrice, 10) +
			`,"spreadBps":` + strconv.FormatInt(st.SpreadBps, 10) +
			`,"lastPrice":` + strconv.FormatInt(st.LastPrice, 10) +
			`,"twap":` + strconv.FormatInt(st.TWAP, 10) +
			`,"volumeBase":` + strconv.FormatInt(st.VolumeBase, 10) +
			`,"volumeQuote":` + strconv.FormatInt(st.VolumeQuote, 10) +
			`,"tradeCount":` + strconv.FormatUint(st.TradeCount, 10) +
			`,"openOrders":` + strconv.Itoa(st.OpenOrders) + `}`)
		return false
	})
	b.WriteString("]")
	return b.String()
}

// GetOrderbookJSON returns L2 bids/asks depth and market stats for marketID as JSON.
func GetOrderbookJSON(marketID string, depth int) string {
	m := mustGetMarket(marketID)
	bids, asks := m.Book.GetDepth(depth)
	st := m.Book.Stats()

	var b strings.Builder
	b.WriteString(`{"marketId":"` + m.ID +
		`","bestBid":` + strconv.FormatInt(st.BestBid, 10) +
		`,"bestAsk":` + strconv.FormatInt(st.BestAsk, 10) +
		`,"midPrice":` + strconv.FormatInt(st.MidPrice, 10) +
		`,"spreadBps":` + strconv.FormatInt(st.SpreadBps, 10) +
		`,"twap":` + strconv.FormatInt(st.TWAP, 10) +
		`,"bids":[`)
	for i, lvl := range bids {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"price":` + strconv.FormatInt(lvl.Price, 10) +
			`,"qty":` + strconv.FormatInt(lvl.TotalQty, 10) +
			`,"orders":` + strconv.Itoa(lvl.OrderCount) + `}`)
	}
	b.WriteString(`],"asks":[`)
	for i, lvl := range asks {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"price":` + strconv.FormatInt(lvl.Price, 10) +
			`,"qty":` + strconv.FormatInt(lvl.TotalQty, 10) +
			`,"orders":` + strconv.Itoa(lvl.OrderCount) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}

// GetTradesJSON returns recent matched fills (newest first) for marketID as JSON.
func GetTradesJSON(marketID string, limit int) string {
	m := mustGetMarket(marketID)
	trades := m.Book.GetRecentTrades(limit)
	var b strings.Builder
	b.WriteString("[")
	for i, tr := range trades {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"tradeId":` + strconv.FormatUint(tr.TradeID, 10) +
			`,"price":` + strconv.FormatInt(tr.Price, 10) +
			`,"baseQty":` + strconv.FormatInt(tr.BaseQty, 10) +
			`,"quoteQty":` + strconv.FormatInt(tr.QuoteQty, 10) +
			`,"takerSide":` + strconv.Itoa(int(tr.TakerSide)) +
			`,"maker":"` + tr.Maker.String() +
			`","taker":"` + tr.Taker.String() +
			`","height":` + strconv.FormatInt(tr.BlockHeight, 10) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

// GetUserStateJSON returns a trader's vault balances (available/locked) and open orders across all markets.
func GetUserStateJSON(addrStr string) string {
	trader := address(addrStr)
	assets := []string{NativeDenom, "kUSD", "kBTC"}

	var b strings.Builder
	b.WriteString(`{"address":"` + addrStr + `","balances":{`)
	for i, a := range assets {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`"` + a + `":{"available":` + strconv.FormatInt(AvailableBalance(trader, a), 10) +
			`,"locked":` + strconv.FormatInt(LockedBalance(trader, a), 10) + `}`)
	}
	b.WriteString(`},"openOrders":[`)
	first := true
	markets.Iterate("", "", func(_ string, val any) bool {
		m := val.(*Market)
		ords := m.Book.GetUserOrders(trader, 50)
		for _, o := range ords {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(`{"marketId":"` + m.ID +
				`","id":` + strconv.FormatUint(o.ID, 10) +
				`,"side":` + strconv.Itoa(int(o.Side)) +
				`,"price":` + strconv.FormatInt(o.Price, 10) +
				`,"origQty":` + strconv.FormatInt(o.OrigQty, 10) +
				`,"remaining":` + strconv.FormatInt(o.Remaining, 10) +
				`,"lockedQuote":` + strconv.FormatInt(o.LockedQuote, 10) +
				`,"height":` + strconv.FormatInt(o.CreatedHeight, 10) + `}`)
		}
		return false
	})
	b.WriteString("]}")
	return b.String()
}
