package closeline2

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed"
)

const (
	realmPath = "/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/closeline2"
	feedPath  = "/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed"
)

// Render is Closeline's page in gnoweb: open markets, one market (":m/7"), one
// receipt (":r/3"), the leaderboard (":leaderboard") or how it works (":how").
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "m/"):
		id, err := strconv.ParseUint(path[2:], 10, 64)
		if err != nil {
			return "Bad market id"
		}
		return renderMarket(id)
	case strings.HasPrefix(path, "r/"):
		id, err := strconv.ParseUint(path[2:], 10, 64)
		if err != nil {
			return "Bad receipt id"
		}
		return renderReceipt(id)
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "how":
		return renderHow()
	}
	return renderHome()
}

func cents(chance float64) string {
	return strconv.FormatFloat(chance*100, 'f', 1, 64) + "¢"
}

func utc(t int64) string { return time.Unix(t, 0).UTC().Format("Mon 2 Jan 15:04 UTC") }

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Closeline\n\n")
	b.WriteString("**Binary options without the broker.** Yes-or-no tickets on real prices: crypto, gold, FX, the S&P 500, tokenized and pre-IPO stocks. ")
	b.WriteString("A YES ticket pays $1 if the answer is yes, a NO ticket pays $1 if no, in test dollars. You trade against a pm-AMM pool this realm holds, and the realm itself settles every market from a public [price log](" + feedPath + ").\n\n")
	b.WriteString("[How it works](" + realmPath + ":how) · [Leaderboard](" + realmPath + ":leaderboard) · Test money only.\n\n")

	var above, vol []*Market
	openList.Iterate("", "", func(k string, _ any) bool {
		m := markets.Get(k).(*Market)
		if m.Kind == KindVol {
			vol = append(vol, m)
		} else {
			above = append(above, m)
		}
		return false
	})
	b.WriteString("## Price tickets\n\n")
	if len(above) == 0 {
		b.WriteString("No open markets right now.\n\n")
	} else {
		b.WriteString("| Market | YES | NO | Trading stops | Pool |\n|---|---|---|---|---|\n")
		for _, m := range above {
			c := m.Chance()
			b.WriteString(ufmt.Sprintf("| [%s](%s:m/%d) | %s | %s | %s | $%s |\n", m.Name(), realmPath, m.ID, cents(c), cents(1-c), stopsIn(m), Dollars(m.Sets)))
		}
		b.WriteString("\n")
	}
	b.WriteString("## Volatility tickets\n\nA bet on how much a price moves, not which way. YES pays if realized volatility ends at or above the strike.\n\n")
	if len(vol) == 0 {
		b.WriteString("No open volatility markets right now.\n\n")
	} else {
		b.WriteString("| Market | YES | NO | Trading stops | Pool |\n|---|---|---|---|---|\n")
		for _, m := range vol {
			c := m.Chance()
			b.WriteString(ufmt.Sprintf("| [%s](%s:m/%d) | %s | %s | %s | $%s |\n", m.Name(), realmPath, m.ID, cents(c), cents(1-c), stopsIn(m), Dollars(m.Sets)))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest receipts\n\n")
	n := 0
	receipts.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Receipt)
		b.WriteString(ufmt.Sprintf("- [Receipt #%d](%s:r/%d): %s, %s, %s\n", r.ID, realmPath, r.ID, feed.AssetName(r.Asset), utc(r.Deadline), summary(r)))
		n++
		return n >= 10
	})
	if n == 0 {
		b.WriteString("None yet.\n")
	}
	return b.String()
}

func stopsIn(m *Market) string {
	d := m.TradingEnd - now()
	switch {
	case d <= 0:
		return "stopped"
	case d < 3600:
		return ufmt.Sprintf("in %dm", d/60)
	case d < 2*86400:
		return ufmt.Sprintf("in %dh %dm", d/3600, d%3600/60)
	default:
		return ufmt.Sprintf("in %dd %dh", d/86400, d%86400/3600)
	}
}

func summary(r *Receipt) string {
	switch {
	case r.How == "void":
		return "void (every ticket paid 50¢)"
	case r.Kind == KindVol:
		return "realized volatility " + pct(r.RealizedBps)
	default:
		return "average " + feed.FormatE8(r.AverageE8) + " over " + strconv.Itoa(len(r.Prices)) + " prices"
	}
}

func renderMarket(id uint64) string {
	m, ok := markets.Get(idKey(id)).(*Market)
	if !ok || m == nil {
		return "# No such market\n"
	}
	var b strings.Builder
	b.WriteString("# " + m.Name() + "\n\n")
	if m.Kind == KindVol {
		b.WriteString(ufmt.Sprintf("**YES pays $1 if %s's realized volatility from %s to %s is at or above %s a year.** ", feed.AssetName(m.Asset), utc(m.Start), utc(m.Deadline), pct(m.StrikeBps)))
		b.WriteString(ufmt.Sprintf("It is measured from prices every %d minutes, each the average of the prices in the %d minutes before. NO pays $1 otherwise.\n\n", m.BucketSecs/60, m.WindowSecs/60))
	} else {
		b.WriteString(ufmt.Sprintf("**YES pays $1 if %s's average price from %s to %s is at or above %s.** NO pays $1 if it is below.\n\n", feed.AssetName(m.Asset), utc(m.Deadline-m.WindowSecs), utc(m.Deadline), feed.FormatE8(m.LevelE8)))
	}
	if m.Status == StatusSettled {
		b.WriteString(ufmt.Sprintf("**Settled: %s.** [Receipt #%d](%s:r/%d)\n\n", m.Result, m.ReceiptID, realmPath, m.ReceiptID))
	} else {
		c := m.Chance()
		b.WriteString(ufmt.Sprintf("| YES | NO | Trading stops | Settles from |\n|---|---|---|---|\n| %s | %s | %s (%s) | %s |\n\n", cents(c), cents(1-c), utc(m.TradingEnd), stopsIn(m), utc(m.Deadline+SettleDelaySecs)))
	}
	b.WriteString(ufmt.Sprintf("Pool: %s YES and %s NO tickets · $%s held for winners · %d trades · $%s traded · %d holders\n\n",
		Dollars(m.X), Dollars(m.Y), Dollars(m.Sets), m.Trades, Dollars(m.Volume), m.Holders))
	b.WriteString(ufmt.Sprintf("Opened at %s by `%s` with $%s at %s", cents(float64(m.OpenChanceBps)/10_000), m.Creator.String(), Dollars(m.Seed), utc(m.OpenedAt)))
	if m.SigmaBps > 0 {
		b.WriteString(ufmt.Sprintf(", priced with %s yearly volatility (%s)", pct(m.SigmaBps), m.SigmaSource))
	}
	b.WriteString(".\n\n")
	if last, ok := feed.Latest(m.Asset); ok {
		b.WriteString(ufmt.Sprintf("Latest %s price in the [log](%s:%s): %s.\n\n", feed.AssetName(m.Asset), feedPath, m.Asset, feed.FormatE8(last.PriceE8)))
	}
	if m.Status != StatusSettled {
		b.WriteString("### Trade with gnokey\n\n```\n")
		b.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath gno.land%s -func Buy -args %d -args yes -args 5000000 -args 0 \\\n  -args PRICE_E8 -args PUBLISH_TIME -args SIGNATURE \\\n  -gas-fee 25000ugnot -gas-wanted 25000000 -remote https://rpc.onyx.testnets.gno.land:443 -chainid onyx-1 KEY\n", realmPath, m.ID))
		b.WriteString("```\n\nThat spends $5 on YES. Every order carries the asset's price signed seconds earlier (get one from the Closeline bot's `/price?asset=` endpoint). Get test dollars with `-func Faucet`.\n")
	}
	return b.String()
}

func renderReceipt(id uint64) string {
	r, ok := receipts.Get(idKey(id)).(*Receipt)
	if !ok || r == nil {
		return "# No such receipt\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Receipt #%d: %s, %s\n\n", r.ID, feed.AssetName(r.Asset), utc(r.Deadline)))
	b.WriteString(ufmt.Sprintf("Rule v%d · **%s** · settled at %s (block %d) by `%s`\n\n", RuleVersion, summary(r), utc(r.SettledAt), r.Height, r.SettledBy.String()))
	b.WriteString(ufmt.Sprintf("Window %s to %s, %s. %s.\n\n", utc(r.WindowStart), utc(r.WindowEnd), r.How, r.Detail))
	b.WriteString("| Market | Result |\n|---|---|\n")
	for i, mid := range r.Markets {
		b.WriteString(ufmt.Sprintf("| [%s](%s:m/%d) | %s |\n", getMarket(mid).Name(), realmPath, mid, r.Results[i]))
	}
	b.WriteString("\nSHA-256 of the receipt text: `" + r.Hash + "`\n\n")
	if len(r.Prices) > 0 {
		b.WriteString("| Published (UTC) | Price | Source |\n|---|---|---|\n")
		for _, p := range r.Prices {
			b.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", time.Unix(p.T, 0).UTC().Format("15:04:05"), feed.FormatE8(p.E8), feed.SourceName(p.Source)))
		}
	}
	if len(r.Boundaries) > 0 {
		b.WriteString("| Boundary (UTC) | Average price | Prices |\n|---|---|---|\n")
		for _, x := range r.Boundaries {
			price := "none"
			if x.E8 > 0 {
				price = feed.FormatE8(x.E8)
			}
			b.WriteString(ufmt.Sprintf("| %s | %s | %d |\n", time.Unix(x.T, 0).UTC().Format("Mon 15:04"), price, x.Count))
		}
	}
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\nProfit on settled positions, from this realm's own records. House wallets are left out.\n\n")
	b.WriteString("| # | Player | Profit | Settled | Won | Trades | Traded |\n|---|---|---|---|---|---|---|\n")
	for i, p := range leaderboard(50) {
		a := p.Addr.String()
		b.WriteString(ufmt.Sprintf("| %d | `%s…%s` | $%s | %d | %d | %d | $%s |\n", i+1, a[:8], a[len(a)-4:], Dollars(p.Realized), p.Settled, p.Wins, p.Trades, Dollars(p.Volume)))
	}
	return b.String()
}

func renderHow() string {
	return `# How Closeline works

1. **A ticket asks one question** about a real price. A YES ticket pays $1 if yes, a NO ticket $1 if no. The price is the chance: a 30¢ YES means the market gives it about 30%. The most you can lose is what you paid.
2. **You trade with a pool, not a broker.** Each market's pm-AMM pool lives in this realm. Every winning ticket is backed by a dollar the realm holds. A 2% fee goes to whoever seeded the pool.
3. **Prices come from a public log.** A reporter bot posts prices from Pyth, Kraken and Jupiter to the [price log](` + feedPath + `). The log keeps a price only if it lands within 60 seconds of its publish time and is newer than the last one, so nothing can be added to a window after it closes.
4. **The realm settles.** After the deadline anyone can call Settle. The realm averages the prices published in the settlement window (15, 30 or 60 minutes, so one trade can't swing it), checks they cover the window with no gap over 2 minutes, and pays every holder in the same transaction. A window with a gap moves to the next full one; if four in a row fail, every ticket pays 50¢.
5. **Every result has a receipt** with every price used and a SHA-256 fingerprint, so anyone can rebuild it from the log.

**Protect** buys "below" tickets under today's price, a simple put. **Big move** pays if the price ends far up or far down; **Stays calm** pays more if it stays in a range. **Volatility tickets** pay if realized volatility ends above a strike.

**What is still trusted:** the reporter chooses which prices to post. It can't change one once posted, and Verify checks each average against Kraken's own prices.
`
}
