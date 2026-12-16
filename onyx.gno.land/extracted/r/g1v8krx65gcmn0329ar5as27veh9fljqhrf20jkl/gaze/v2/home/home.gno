// Package home renders the Gaze market directory on gnoweb.
package home

import (
	"chain/markdown"
	"strconv"
	"strings"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v2/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v2/router"
)

const site = "https://gazeprotocol.org"

// Render shows open markets from the latest page of the Live registry.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("[![Gaze](https://github.com/gaze-protocol.png?size=200)](" + site + ")\n\n")
	b.WriteString("# Gaze\n\nPrediction markets on Gno.land’s Onyx testnet. ")
	b.WriteString("**[gazeprotocol.org](" + site + ")**\n\n")
	b.WriteString("[Open the app](" + site + "/app/live/markets/), connect your wallet and choose YES or NO.\n\n")
	b.WriteString("## Live markets\n\n")

	start := pamm.MarketCount() - router.FrontendMaxMarkets
	if start < 0 {
		start = 0
	}
	ids := pamm.Markets(start, router.FrontendMaxMarkets)
	shown := 0
	for i := len(ids) - 1; i >= 0 && shown < 6; i-- {
		id := ids[i]
		if !router.IsBootstrapped(id) || !pamm.TradingOpen(id) {
			continue
		}
		m := router.GetMarketSummary(id)
		b.WriteString("**[" + title(m.Description) + "](" + site + "/app/live/market/?id=" + id + ")**  \n")
		if m.ReserveYes.IsZero() || m.ReserveNo.IsZero() {
			b.WriteString("No pool liquidity.\n\n")
		} else {
			b.WriteString("YES **" + percent(m.PriceBps) + "** · NO **" + percent(10000-m.PriceBps) + "**  \n")
			b.WriteString("Pool liquidity: " + shares(m.ReserveYes.String()) + " YES / " + shares(m.ReserveNo.String()) + " NO\n\n")
		}
		shown++
	}
	if shown == 0 {
		b.WriteString("No recent markets are open.\n")
	}
	return b.String()
}

// Keep untrusted questions on one line inside their own link label.
func title(s string) string {
	for i := range s {
		if i >= 180 {
			s = s[:i] + "…"
			break
		}
	}
	s = strings.Join(strings.Fields(markdown.StripBidiAndZeroWidth(s)), " ")
	if s == "" {
		return "Untitled market"
	}
	// Gno 1.9 escapes math delimiters natively; 1.8 leaves them bare.
	return strings.ReplaceAll(markdown.EscapeInline(s), markdown.EscapeInline("$"), "\\$")
}

func percent(bps int64) string {
	return decimal(strconv.FormatInt(bps, 10), 2) + "%"
}

func shares(raw string) string {
	return decimal(raw, 6)
}

// Insert the decimal point without narrowing a uint256 amount to an int64.
func decimal(raw string, places int) string {
	if len(raw) <= places {
		raw = strings.Repeat("0", places+1-len(raw)) + raw
	}
	i := len(raw) - places
	return strings.TrimSuffix(strings.TrimRight(raw[:i]+"."+raw[i:], "0"), ".")
}
