package closeline2

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Read-only JSON for apps (query with vm/qeval). Amounts are units (1_000_000 = $1),
// prices are ×1e8, times are unix seconds.

func q(s string) string { return strconv.Quote(s) }

func f64(v float64) string { return strconv.FormatFloat(v, 'g', 17, 64) }

func marketJSON(m *Market) string {
	return ufmt.Sprintf(`{"id":%d,"kind":%s,"asset":%s,"round":%s,"label":%s,"name":%s,`+
		`"level":%d,"strikeBps":%d,"deadline":%d,"windowSecs":%d,"start":%d,"bucketSecs":%d,"tradingEnd":%d,`+
		`"creator":%s,"house":%t,"openedAt":%d,"seed":%d,"openChanceBps":%d,"sigmaBps":%d,"sigmaSource":%s,`+
		`"x":%d,"y":%d,"l0":%s,"lastAccrual":%d,"chance":%s,"sets":%d,"fees":%d,"volume":%d,"trades":%d,"holders":%d,`+
		`"status":%s,"result":%s,"receipt":%d}`,
		m.ID, q(m.Kind), q(m.Asset), q(m.Round), q(m.Label), q(m.Name()),
		m.LevelE8, m.StrikeBps, m.Deadline, m.WindowSecs, m.Start, m.BucketSecs, m.TradingEnd,
		q(m.Creator.String()), IsHouse(m.Creator), m.OpenedAt, m.Seed, m.OpenChanceBps, m.SigmaBps, q(m.SigmaSource),
		m.X, m.Y, f64(m.L0), m.LastAccrual, f64(m.Chance()), m.Sets, m.Fees, m.Volume, m.Trades, m.Holders,
		q(m.Status), q(m.Result), m.ReceiptID)
}

// MarketsJSON lists markets: which = "open" (not settled), "settled", or "all".
// since (unix seconds) keeps only markets whose deadline is at or after it (0 = all).
func MarketsJSON(which string, since int64) string {
	var parts []string
	add := func(m *Market) {
		if since > 0 && m.Deadline < since {
			return
		}
		if which == "settled" && m.Status != StatusSettled {
			return
		}
		parts = append(parts, marketJSON(m))
	}
	if which == "open" {
		openList.Iterate("", "", func(k string, _ any) bool {
			add(markets.Get(k).(*Market))
			return false
		})
	} else {
		markets.Iterate("", "", func(_ string, v any) bool {
			add(v.(*Market))
			return false
		})
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// MarketJSON is one market.
func MarketJSON(id uint64) string { return marketJSON(getMarket(id)) }

// PositionsJSON is everything an address holds or held, market by market.
func PositionsJSON(addr string) string {
	var parts []string
	markets.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Market)
		p, ok := m.positions.Get(addr).(*Position)
		if !ok || p == nil {
			return false
		}
		parts = append(parts, ufmt.Sprintf(`{"id":%d,"yes":%d,"no":%d,"spent":%d,"received":%d,"payout":%d}`,
			m.ID, p.Yes, p.No, p.Spent, p.Received, p.Payout))
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

func receiptJSON(r *Receipt, full bool) string {
	var windowSecs, bucketSecs int64
	if len(r.Markets) > 0 {
		m0 := getMarket(r.Markets[0])
		windowSecs, bucketSecs = m0.WindowSecs, m0.BucketSecs
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf(`{"id":%d,"kind":%s,"asset":%s,"deadline":%d,"windowSecs":%d,"bucketSecs":%d,"windowStart":%d,"windowEnd":%d,"how":%s,"detail":%s,`+
		`"average":%d,"realizedBps":%d,"hash":%s,"settledAt":%d,"settledBy":%s,"height":%d,"priceCount":%d,"markets":[`,
		r.ID, q(r.Kind), q(r.Asset), r.Deadline, windowSecs, bucketSecs, r.WindowStart, r.WindowEnd, q(r.How), q(r.Detail),
		r.AverageE8, r.RealizedBps, q(r.Hash), r.SettledAt, q(r.SettledBy.String()), r.Height, len(r.Prices)))
	for i, id := range r.Markets {
		if i > 0 {
			b.WriteString(",")
		}
		m := getMarket(id)
		b.WriteString(ufmt.Sprintf(`{"id":%d,"name":%s,"level":%d,"strikeBps":%d,"result":%s}`, id, q(m.Name()), m.LevelE8, m.StrikeBps, q(r.Results[i])))
	}
	b.WriteString("]")
	if full {
		b.WriteString(`,"prices":[`)
		for i, p := range r.Prices {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(ufmt.Sprintf(`[%d,%d,%d]`, p.T, p.E8, p.Source))
		}
		b.WriteString(`],"boundaries":[`)
		for i, x := range r.Boundaries {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(ufmt.Sprintf(`[%d,%d,%d]`, x.T, x.E8, x.Count))
		}
		b.WriteString(`],"text":` + q(r.Text()))
	}
	b.WriteString("}")
	return b.String()
}

// ReceiptJSON is one receipt with every price it used and its canonical text.
func ReceiptJSON(id uint64) string { return receiptJSON(getReceipt(id), true) }

// ReceiptsJSON lists the newest receipts first, without their prices.
func ReceiptsJSON(limit int) string {
	var parts []string
	receipts.ReverseIterate("", "", func(_ string, v any) bool {
		parts = append(parts, receiptJSON(v.(*Receipt), false))
		return limit > 0 && len(parts) >= limit
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// LeaderboardJSON ranks players (house wallets left out) by realized profit.
func LeaderboardJSON(limit int) string {
	var parts []string
	for _, p := range leaderboard(limit) {
		parts = append(parts, ufmt.Sprintf(`{"addr":%s,"trades":%d,"volume":%d,"settled":%d,"wins":%d,"realized":%d}`,
			q(p.Addr.String()), p.Trades, p.Volume, p.Settled, p.Wins, p.Realized))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// StatsJSON is a few totals for the front page.
func StatsJSON() string {
	var players, trades int
	var volume int64
	for _, p := range leaderboard(0) {
		players++
		trades += p.Trades
		volume += p.Volume
	}
	return ufmt.Sprintf(`{"markets":%d,"open":%d,"receipts":%d,"players":%d,"trades":%d,"volume":%d,"paused":%t,"now":%d}`,
		markets.Size(), openList.Size(), receipts.Size(), players, trades, volume, paused, now())
}

// AccountJSON is an address's test dollar balance and when it can next use the faucet.
func AccountJSON(addr string) string {
	who := address(addr)
	next := int64(0)
	if v, ok := lastFaucet.Get(addr).(int64); ok {
		next = v + FaucetEverySecs
	}
	return ufmt.Sprintf(`{"dollars":%d,"faucetFrom":%d,"house":%t}`, BalanceOf(who), next, IsHouse(who))
}
