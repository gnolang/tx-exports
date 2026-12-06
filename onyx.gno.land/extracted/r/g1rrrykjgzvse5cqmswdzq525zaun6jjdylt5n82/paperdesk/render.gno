package paperdesk

import (
	"sort"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// base is the realm path used for links. deploy.sh rewrites it to the
// final on-chain path before publishing.
const base = "/r/g1rrrykjgzvse5cqmswdzq525zaun6jjdylt5n82/paperdesk"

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

	b.WriteString("## Prices\n\n| Symbol | Last | Updated (UTC) | Source |\n|---|---|---|---|\n")
	n := 0
	series.Iterate("", "", func(sym string, v interface{}) bool {
		n++
		s := v.(*Series)
		if last, ok := s.last(); ok {
			b.WriteString("| [" + sym + "](" + base + ":s/" + sym + ") | " + fmtPrice(last.Price) + " | " +
				time.Unix(last.Time, 0).UTC().Format("2006-01-02 15:04") + " | " + sanitize.InlineText(last.Source) + " |\n")
		} else {
			b.WriteString("| " + sym + " | — | — | — |\n")
		}
		return false
	})
	if n == 0 {
		b.WriteString("| _no symbols listed yet_ | | | |\n")
	}

	rows := leaderboard()
	b.WriteString("\n## Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("_No players yet. Call `Join` to be the first._\n")
		return b.String()
	}
	b.WriteString("| # | Player | Equity | Return | Closed trades | Win rate |\n|---|---|---|---|---|---|\n")
	for i, r := range rows {
		if i == 20 {
			break
		}
		ret := (r.equity - StartCash) * 1_000_000 / StartCash
		wr := "—"
		if r.acc.Trades > 0 {
			wr = fmtPct(int64(r.acc.Wins) * 1_000_000 / int64(r.acc.Trades))
		}
		b.WriteString("| " + itoa(int64(i+1)) + " | [" + r.acc.Handle + "](" + base + ":u/" + r.acc.Handle + ") | " +
			fmtUSD(r.equity) + " | " + fmtPct(ret) + " | " + itoa(int64(r.acc.Trades)) + " | " + wr + " |\n")
	}
	b.WriteString("\n" + itoa(int64(len(rows))) + " player(s) in total.\n")
	return b.String()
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
	b.WriteString("- Equity: **" + fmtUSD(eq) + "** (" + fmtPct((eq-StartCash)*1_000_000/StartCash) + ")\n")
	b.WriteString("- Cash: " + fmtUSD(a.Cash) + "\n")
	b.WriteString("- Realised P&L net of fees: " + fmtUSD(a.Realized) + "\n")
	b.WriteString("- Closed trades: " + itoa(int64(a.Trades)) + ", wins: " + itoa(int64(a.Wins)) + "\n\n")

	b.WriteString("## Open positions\n\n")
	if len(a.Open) == 0 {
		b.WriteString("_none_\n")
	} else {
		b.WriteString("| ID | Symbol | Side | Notional | Entry | Mark | Unrealised | Note |\n|---|---|---|---|---|---|---|---|\n")
		for _, p := range a.Open {
			mark := p.Entry
			if v, ok := tget(&series, p.Symbol); ok {
				if last, ok := v.(*Series).last(); ok {
					mark = last.Price
				}
			}
			b.WriteString("| " + itoa(int64(p.ID)) + " | " + p.Symbol + " | " + sideName(p.Side) + " | " + fmtUSD(p.Notional) +
				" | " + fmtPrice(p.Entry) + " | " + fmtPrice(mark) + " | " + fmtUSD(pnl(p.Side, p.Notional, p.Entry, mark)) +
				" | " + sanitize.InlineText(p.Note) + " |\n")
		}
	}
	b.WriteString("\n## Trade journal (last " + itoa(MaxClosed) + ")\n\n")
	if len(a.Closed) == 0 {
		b.WriteString("_none yet_\n")
	} else {
		b.WriteString("| ID | Symbol | Side | Notional | Entry | Exit | P&L (before fees) | Note |\n|---|---|---|---|---|---|---|---|\n")
		for i := len(a.Closed) - 1; i >= 0; i-- {
			t := a.Closed[i]
			b.WriteString("| " + itoa(int64(t.ID)) + " | " + t.Symbol + " | " + sideName(t.Side) + " | " + fmtUSD(t.Notional) +
				" | " + fmtPrice(t.Entry) + " | " + fmtPrice(t.Exit) + " | " + fmtUSD(t.Pnl) + " | " + sanitize.InlineText(t.Note) + " |\n")
		}
	}
	b.WriteString("\n[Home](" + base + ")\n")
	return b.String()
}

func renderSymbol(sym string) string {
	v, ok := tget(&series, sym)
	if !ok {
		return "# Unknown symbol\n\n[Home](" + base + ")\n"
	}
	s := v.(*Series)
	var b strings.Builder
	b.WriteString("# " + sym + "\n\n")
	if len(s.Points) == 0 {
		b.WriteString("_no prices posted yet_\n\n[Home](" + base + ")\n")
		return b.String()
	}
	b.WriteString("```\n" + chart(s.Points, 12) + "```\n\n")
	b.WriteString("| Time (UTC) | Price | Source |\n|---|---|---|\n")
	for i := len(s.Points) - 1; i >= 0 && i >= len(s.Points)-30; i-- {
		p := s.Points[i]
		b.WriteString("| " + time.Unix(p.Time, 0).UTC().Format("2006-01-02 15:04") + " | " + fmtPrice(p.Price) + " | " +
			sanitize.InlineText(p.Source) + " |\n")
	}
	b.WriteString("\n[Home](" + base + ")\n")
	return b.String()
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
4. **Prices** are posted by whitelisted feeders from public market data. A price older than the staleness limit (default 48 h) cannot be traded against, and a single update that moves more than 50% is rejected.
5. **Equity** = cash + collateral + unrealised P&L at the latest price. The leaderboard ranks by equity.

All arithmetic is integer fixed-point (micro-USD). This is a game: no real money, no investment advice.

[Home](` + base + `)
`
}
