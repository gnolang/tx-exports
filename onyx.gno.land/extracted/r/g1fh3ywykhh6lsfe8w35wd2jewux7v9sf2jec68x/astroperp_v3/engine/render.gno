package engine

import (
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
)

// Render renders a GnoWeb markdown overview of markets, LP vault metrics, and recent trades.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroPerp Perpetual Futures Engine\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + " · **CloseOnly:** " + strconv.FormatBool(closeOnly) + "\n")
	b.WriteString("- **LP Pool:** " + types_v2.FormatFixed(lp_vault.LPPoolAusdc(), 6) + " aUSDC\n")
	b.WriteString("- **Insurance Fund:** " + types_v2.FormatFixed(lp_vault.InsuranceAusdc(), 6) + " aUSDC\n")
	b.WriteString("- **Treasury ugnot:** " + strconv.FormatUint(lp_vault.TreasuryUgnot(), 10) + " ugnot\n")
	b.WriteString("- **Open Positions:** " + strconv.Itoa(positions.Size()) + " · **Pending Orders:** " + strconv.Itoa(orders.Size()) + "\n")
	var cowMatched, cowSaved, cowBatches uint64
	for _, id := range marketIDs {
		if rec, ok := getMarket(id); ok {
			cowMatched = satAdd64(cowMatched, rec.state.TotalCowMatchedUSD)
			cowSaved = satAdd64(cowSaved, rec.state.TotalCowFeeSavedUSD)
			cowBatches = satAdd64(cowBatches, rec.state.TotalCowBatches)
		}
	}
	b.WriteString("- **CoW Matched:** $" + types_v2.FormatFixed(cowMatched, 8) + " · **Fee Saved:** $" + types_v2.FormatFixed(cowSaved, 8) + " · **CoW Batches:** " + strconv.FormatUint(cowBatches, 10) + "\n\n")

	if len(marketIDs) > 0 {
		b.WriteString("## Markets\n\n")
		b.WriteString("| Market | Feed | Max Lev | Long OI (USD) | Short OI (USD) | Status |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
		for _, id := range marketIDs {
			rec, ok := getMarket(id)
			if !ok {
				continue
			}
			status := "ACTIVE"
			if rec.cfg.Paused {
				status = "PAUSED"
			} else if rec.cfg.ReduceOnly {
				status = "REDUCE_ONLY"
			}
			feedLabel := rec.cfg.FeedID
			if rec.cfg.IsRatio() {
				feedLabel = rec.cfg.FeedID + " / " + rec.cfg.QuoteFeedID
			}
			b.WriteString(
				"| " + rec.cfg.MarketID +
					" | " + feedLabel +
					" | " + strconv.FormatUint(rec.cfg.MaxLeverageBps/10000, 10) + "x" +
					" | $" + types_v2.FormatFixed(rec.state.LongSizeUSD, 8) +
					" | $" + types_v2.FormatFixed(rec.state.ShortSizeUSD, 8) +
					" | " + status + " |\n",
			)
		}
		b.WriteString("\n")
	}

	trades := recentTradesList(16)
	if len(trades) == 0 {
		b.WriteString("_No perpetual trades settled yet._\n")
		return b.String()
	}

	b.WriteString("## Recent Trades\n\n")
	b.WriteString("| Order | Market | Side | Type | Size USD | Exec Price | Realized PnL |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for _, tr := range trades {
		b.WriteString(
			"| #" + strconv.FormatUint(tr.OrderID, 10) +
				" | " + tr.MarketID +
				" | " + tr.Side +
				" | " + tr.OrderType +
				" | $" + types_v2.FormatFixed(tr.SizeUSD, 8) +
				" | $" + types_v2.FormatFixed(tr.ExecPrice, 8) +
				" | " + tr.RealizedPnL.String() + " |\n",
		)
	}
	return b.String()
}
