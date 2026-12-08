package tankard

import (
	"strconv"
	"strings"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// Render serves the Tankard board as markdown for gnoweb.
//
//	"" or "/"       the tavern board: open markets, then settled ones
//	"/leaderboard"  the winnings leaderboard
//	"/about"        what Tankard is and how it works
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch path {
	case "", "/":
		return renderBoard()
	case "leaderboard":
		return renderLeaderboard()
	case "about":
		return renderAbout()
	default:
		if strings.HasPrefix(path, "market/") {
			id, err := strconv.ParseUint(strings.TrimPrefix(path, "market/"), 10, 64)
			if err == nil {
				return renderMarket(id)
			}
		}
		return "# Not found\n\nNo such page. Back to the [bar](/)."
	}
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tankard\n\n")
	b.WriteString("*The Gno.land tavern's prediction market. Stake GNOT on what happens next; winners split the pot.*\n\n")
	b.WriteString("[Leaderboard](/leaderboard) · [About](/about)\n\n")

	if len(marketIDs) == 0 {
		b.WriteString("The bar just opened - no markets yet. Check back soon.\n")
		return b.String()
	}

	open, settled := splitMarkets()
	b.WriteString("## Open markets\n\n")
	if len(open) == 0 {
		b.WriteString("*No open markets right now.*\n\n")
	}
	for _, m := range open {
		writeMarketRow(&b, m)
	}
	if len(settled) > 0 {
		b.WriteString("## Settled\n\n")
		for _, m := range settled {
			writeMarketRow(&b, m)
		}
	}
	return b.String()
}

func writeMarketRow(b *strings.Builder, m *pm.Market) {
	b.WriteString("### [" + m.Question + "](/market/" + uitoa(m.ID) + ")\n\n")
	if m.Category != "" {
		b.WriteString("`" + m.Category + "` ")
	}
	b.WriteString(statusBadge(m) + " · pot **" + gnot(m.TotalPool()) + "** · " + strconv.Itoa(m.DistinctBettors) + " at the bar\n\n")
	for i, o := range m.Outcomes {
		line := "- **" + o.Name + "** — " + gnot(o.Pool)
		if m.Status == pm.Open {
			line += " (" + m.OddsText(i) + ", pays " + m.MultiplierText(i) + ")"
		}
		if m.Status == pm.Resolved && i == m.WinningOutcome {
			line += " ✅ **won**"
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\nBets close " + m.CloseTime.Format("2006-01-02 15:04 UTC") + "\n\n")
}

func renderMarket(mid uint64) string {
	m := markets[mid]
	if m == nil {
		return "# Not found\n\nNo such market. Back to the [bar](/)."
	}
	var b strings.Builder
	b.WriteString("# " + m.Question + "\n\n")
	writeMarketRow(&b, m)
	if m.Source != "" {
		b.WriteString("Result source: " + m.Source + "\n\n")
	}
	if m.Status == pm.Resolved {
		b.WriteString("**Result: " + m.Outcomes[m.WinningOutcome].Name + "** — " + m.ResolutionNote + "\n\n")
	}
	if m.Status == pm.Void {
		b.WriteString("**Voided** — " + m.ResolutionNote + ". All stakes refundable.\n\n")
	}
	b.WriteString("Back to the [bar](/).\n")
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# 🏆 Tankard leaderboard\n\n")
	top := TopWinners(20)
	if len(top) == 0 {
		b.WriteString("*No winnings claimed yet.*\n")
		return b.String()
	}
	b.WriteString("| # | Bettor | Net winnings |\n|---|---|---|\n")
	for i, e := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + e.Address.String() + "` | " + gnot(e.NetWon) + " |\n")
	}
	b.WriteString("\nBack to the [bar](/).\n")
	return b.String()
}

func renderAbout() string {
	return `# About Tankard

Tankard is a parimutuel prediction market living entirely on Gno.land.

- **Stake** GNOT on the outcome you believe in.
- **The pot** is shared by the winners in proportion to their stake when the market settles.
- **The house** keeps a 2% fee on the losing pool. That's it.
- **Refunds**: if a market is voided, every stake comes back in full.

Everything is on-chain: markets, bets, results, payouts, and the leaderboard.
The parimutuel math is a separate importable package (see the source tab).

*Drink responsibly. Bet more so.*
`
}

// --- helpers ---

func splitMarkets() (open, settled []*pm.Market) {
	for i := len(marketIDs) - 1; i >= 0; i-- {
		m := markets[marketIDs[i]]
		if m.Status == pm.Open {
			open = append(open, m)
		} else {
			settled = append(settled, m)
		}
	}
	return open, settled
}

func statusBadge(m *pm.Market) string {
	switch m.Status {
	case pm.Open:
		if now().Before(m.CloseTime) {
			return "🟢 open"
		}
		return "🟠 awaiting result"
	case pm.Resolved:
		return "✅ resolved"
	case pm.Void:
		return "⚫ void"
	}
	return "unknown"
}

// gnot formats ugnot as GNOT with up to 6 decimals, trimmed.
func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return itoa(whole) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return itoa(whole) + "." + fs + " GNOT"
}
