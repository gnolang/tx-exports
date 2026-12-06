package paperdesk

import (
	"sort"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// base is the realm path used for links. deploy.sh rewrites it to the
// final on-chain path before publishing.
const base = "/r/g1rrrykjgzvse5cqmswdzq525zaun6jjdylt5n82/paperdesk/v2"

// Render serves:
//
//	""            home: prices + leaderboard
//	"u/<handle>"  one player's account, positions and trade journal
//	"s/<SYMBOL>"  price history with a text chart
//	"rules"       how the desk works
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case strings.HasPrefix(path, "u/"):
		return renderPlayer(strings.TrimPrefix(path, "u/"))
	case strings.HasPrefix(path, "s/"):
		return renderSymbol(strings.TrimPrefix(path, "s/"))
	}
	return "# Not found\n\nNo such page: " + sanitize.InlineCode(path) + "\n\n[Home](" + base + ")\n"
}

type row struct {
	acc    *Account
	equity int64
}

// byEquity sorts rows by equity descending, then by join time ascending.
type byEquity []row

func (r byEquity) Len() int      { return len(r) }
func (r byEquity) Swap(i, j int) { r[i], r[j] = r[j], r[i] }
func (r byEquity) Less(i, j int) bool {
	if r[i].equity != r[j].equity {
		return r[i].equity > r[j].equity
	}
	return r[i].acc.Joined < r[j].acc.Joined
}

func leaderboard() []row {
	var rows []row
	players.Iterate("", "", func(_ string, v interface{}) bool {
		a := v.(*Account)
		rows = append(rows, row{a, equity(a)})
		return false
	})
	sort.Sort(byEquity(rows))
	return rows
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# PaperDesk — an on-chain paper-trading league\n\n")
	b.WriteString("Join, take long/short positions at public prices, and leave a note on every trade. ")
	b.WriteString("Nothing here moves real money. [How it works](" + base + ":rules)\n\n")

	nPlayers, nOpen, nClosed := totals()
	b.WriteString("**" + itoa(int64(nPlayers)) + "** players · **" + itoa(int64(nOpen)) + "** open positions · **" +
		itoa(int64(nClosed)) + "** closed trades\n\n")

	b.WriteString("## Play in three calls\n\n")
	b.WriteString("1. [`Join`](" + base + "$help&func=Join) — pick a handle, receive $100,000 paper cash\n")
	b.WriteString("2. [`Open`](" + base + "$help&func=Open) — go long or short BTC, ETH or SOL, with a public note on why\n")
	b.WriteString("3. [`Close`](" + base + "$help&func=Close) — bank the result and climb the leaderboard\n\n")
	b.WriteString("_You need a Gno wallet (for example [Adena](https://adena.app)) and free testnet GNOT from the [faucet](https://faucet.gno.land)._\n\n")

	now := time.Now().Unix()
	b.WriteString("## Prices\n\n| Symbol | Last | Change | Trend | Updated (UTC) | Age | Source |\n|---|---|---|---|---|---|---|\n")
	n := 0
	series.Iterate("", "", func(sym string, v interface{}) bool {
		n++
		s := v.(*Series)
		if last, ok := s.last(); ok {
			chg := "—"
			if ppm, span, ok := s.change(); ok {
				chg = fmtSignedPct(ppm) + " / " + fmtAge(span)
			}
			age := fmtAge(now - last.Time)
			if now-last.Time > maxStale {
				age += " **STALE**"
			}
			b.WriteString("| [" + sym + "](" + base + ":s/" + sym + ") | " + fmtPrice(last.Price) + " | " + chg + " | " + spark(s.Points, 24) + " | " +
				time.Unix(last.Time, 0).UTC().Format("2006-01-02 15:04") + " | " + age + " | " + sanitize.InlineText(last.Source) + " |\n")
		} else {
			b.WriteString("| " + sym + " | — | — | — | — | — | — |\n")
		}
		return false
	})
	if n == 0 {
		b.WriteString("| _no symbols listed yet_ | | | | | | |\n")
	}

	rows := leaderboard()
	b.WriteString("\n## Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("_No players yet. Call `Join` to be the first._\n")
	} else {
		b.WriteString("| # | Player | Equity | Return | Open | Closed | Win rate |\n|---|---|---|---|---|---|---|\n")
		for i, r := range rows {
			if i == 20 {
				break
			}
			wr := "—"
			if r.acc.Trades > 0 {
				wr = fmtPct(int64(r.acc.Wins) * 1_000_000 / int64(r.acc.Trades))
			}
			b.WriteString("| " + itoa(int64(i+1)) + " | [" + r.acc.Handle + "](" + base + ":u/" + r.acc.Handle + ") | " +
				fmtUSD(r.equity) + " | " + fmtSignedPct(retPPM(r.equity)) + " | " + itoa(int64(len(r.acc.Open))) + " | " +
				itoa(int64(r.acc.Trades)) + " | " + wr + " |\n")
		}
	}

	b.WriteString("\n## Recent activity\n\n")
	if len(feed) == 0 {
		b.WriteString("_nothing yet_\n")
	}
	for i := len(feed) - 1; i >= 0; i-- {
		e := feed[i]
		b.WriteString("- `" + time.Unix(e.Time, 0).UTC().Format("01-02 15:04") + "` " + e.Text + "\n")
	}
	return b.String()
}

// retPPM is the return of an equity figure versus the starting cash.
func retPPM(eq int64) int64 { return (eq - StartCash) * 1_000_000 / StartCash }

// totals counts players, open positions and closed trades.
func totals() (players_, open, closed int) {
	players.Iterate("", "", func(_ string, v interface{}) bool {
		a := v.(*Account)
		players_++
		open += len(a.Open)
		closed += a.Trades
		return false
	})
	return
}

func renderPlayer(handle string) string {
	addrStr, ok := tget(&handles, handle)
	if !ok {
		return "# Unknown player\n\n[Home](" + base + ")\n"
	}
	pv, _ := tget(&players, addrStr.(string))
	a := pv.(*Account)
	eq := equity(a)
	var b strings.Builder
	b.WriteString("# " + a.Handle + "\n\n")
	b.WriteString("Address: " + sanitize.InlineCode(a.Addr.String()) + "\n\n")
	rank, total := rankOf(a)
	b.WriteString("- Rank: **#" + itoa(int64(rank)) + "** of " + itoa(int64(total)) + "\n")
	b.WriteString("- Equity: **" + fmtUSD(eq) + "** (" + fmtSignedPct(retPPM(eq)) + ")\n")
	b.WriteString("- Cash: " + fmtUSD(a.Cash) + "\n")
	b.WriteString("- Realised P&L net of fees: " + fmtUSD(a.Realized) + "\n")
	b.WriteString("- Closed trades: " + itoa(int64(a.Trades)) + ", wins: " + itoa(int64(a.Wins)) + "\n\n")

	b.WriteString("## Open positions\n\n")
	if len(a.Open) == 0 {
		b.WriteString("_none_\n")
	} else {
		b.WriteString("| # | Position | Size | Entry | Mark | P&L | Note |\n|---|---|---|---|---|---|---|\n")
		for _, p := range a.Open {
			mark := p.Entry
			if v, ok := tget(&series, p.Symbol); ok {
				if last, ok := v.(*Series).last(); ok {
					mark = last.Price
				}
			}
			b.WriteString("| " + itoa(int64(p.ID)) + " | " + sideName(p.Side) + " " + p.Symbol + " | " + fmtUSD(p.Notional) +
				" | " + fmtPrice(p.Entry) + " | " + fmtPrice(mark) + " | " + fmtUSD(pnl(p.Side, p.Notional, p.Entry, mark)) +
				" | " + sanitize.InlineText(p.Note) + " |\n")
		}
	}
	b.WriteString("\n## Trade journal (last " + itoa(MaxClosed) + ")\n\n")
	if len(a.Closed) == 0 {
		b.WriteString("_none yet_\n")
	} else {
		b.WriteString("| # | Position | Size | Entry | Exit | P&L (before fees) | Note |\n|---|---|---|---|---|---|---|\n")
		for i := len(a.Closed) - 1; i >= 0; i-- {
			t := a.Closed[i]
			b.WriteString("| " + itoa(int64(t.ID)) + " | " + sideName(t.Side) + " " + t.Symbol + " | " + fmtUSD(t.Notional) +
				" | " + fmtPrice(t.Entry) + " | " + fmtPrice(t.Exit) + " | " + fmtUSD(t.Pnl) + " | " + sanitize.InlineText(t.Note) + " |\n")
		}
	}
	b.WriteString("\n[Home](" + base + ")\n")
	return b.String()
}

// rankOf returns the 1-based leaderboard rank of a and the player count.
func rankOf(a *Account) (int, int) {
	rows := leaderboard()
	for i, r := range rows {
		if r.acc == a {
			return i + 1, len(rows)
		}
	}
	return 0, len(rows)
}

func renderSymbol(sym string) string {
	v, ok := tget(&series, sym)
	if !ok {
		return "# Unknown symbol\n\n[Home](" + base + ")\n"
	}
	s := v.(*Series)
	var b strings.Builder
	b.WriteString("# " + sym + "\n\n")
	if last, ok := s.last(); ok {
		line := "Latest **" + fmtPrice(last.Price) + "**"
		if ppm, span, ok := s.change(); ok {
			line += " (" + fmtSignedPct(ppm) + " over " + fmtAge(span) + ")"
		}
		b.WriteString(line + ", posted " + fmtAge(time.Now().Unix()-last.Time) + " ago by feeder " + sanitize.InlineCode(last.Feeder.String()) + "\n\n")
	}
	if len(s.Points) == 0 {
		b.WriteString("_no prices posted yet_\n\n[Home](" + base + ")\n")
		return b.String()
	}
	b.WriteString("```\n" + chart(tail(s.Points, 60), 10) + "```\n\n")
	b.WriteString("| Time (UTC) | Price | Source |\n|---|---|---|\n")
	for i := len(s.Points) - 1; i >= 0 && i >= len(s.Points)-30; i-- {
		p := s.Points[i]
		b.WriteString("| " + time.Unix(p.Time, 0).UTC().Format("2006-01-02 15:04") + " | " + fmtPrice(p.Price) + " | " +
			sanitize.InlineText(p.Source) + " |\n")
	}
	b.WriteString("\n[Home](" + base + ")\n")
	return b.String()
}

// tail returns the newest n points.
func tail(pts []Point, n int) []Point {
	if len(pts) > n {
		return pts[len(pts)-n:]
	}
	return pts
}

// chart draws the series as a text chart, one column per point, rows tall.
func chart(pts []Point, rows int) string {
	lo, hi := pts[0].Price, pts[0].Price
	for _, p := range pts {
		if p.Price < lo {
			lo = p.Price
		}
		if p.Price > hi {
			hi = p.Price
		}
	}
	span := hi - lo
	var b strings.Builder
	for r := rows - 1; r >= 0; r-- {
		for _, p := range pts {
			lvl := 0
			if span > 0 {
				lvl = int((p.Price - lo) * int64(rows-1) / span)
			}
			if lvl == r {
				b.WriteString("*")
			} else if lvl > r {
				b.WriteString("|")
			} else {
				b.WriteString(" ")
			}
		}
		b.WriteString("\n")
	}
	b.WriteString("low " + fmtPrice(lo) + "  high " + fmtPrice(hi) + "  points " + itoa(int64(len(pts))) + "\n")
	return b.String()
}

func renderRules() string {
	return `# PaperDesk rules

1. **Join** with a handle (3-16 chars, a-z 0-9 _). You get $100,000 paper cash.
2. **Open** a long or short on a listed symbol, $1 to $1,000,000 notional, at the latest posted price. The notional is held as collateral (no leverage) and a 0.05% fee is charged on each side. Up to 10 open positions. Every trade has a public note (max 140 chars).
3. **Close** a position at the latest posted price. A position can never lose more than its collateral.
4. **Prices** are posted by whitelisted feeders from public market data. A price older than the staleness limit (default 12 h) cannot be traded against, and a single update that moves more than 50% within 24 h of the previous one is rejected.
5. **Equity** = cash + collateral + unrealised P&L at the latest price. The leaderboard ranks by equity.

All arithmetic is integer fixed-point (micro-USD). This is a game: no real money, no investment advice.

[Home](` + base + `)
`
}
