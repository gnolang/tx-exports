package clarity

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g10wnkk4sc2y6ezan0q935vphqe2kunyhmw6echf/odds"
)

const realmPath = "/r/g10wnkk4sc2y6ezan0q935vphqe2kunyhmw6echf/clarity"

// Render serves gnoweb:
//
//	""                 markets list
//	"market/<id>"      market detail
//	"user/<address>"   a user's positions
func Render(path string) string {
	switch {
	case path == "":
		return renderList()
	case strings.HasPrefix(path, "market/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "market/"), 10, 64)
		if err != nil || id == 0 || id > uint64(len(markets)) {
			return "# Market not found\n\n[← All markets](" + realmPath + ")"
		}
		return renderMarket(markets[id-1])
	case strings.HasPrefix(path, "user/"):
		return renderUser(address(strings.TrimPrefix(path, "user/")))
	}
	return "# Not found\n\n[← All markets](" + realmPath + ")"
}

func renderList() string {
	var b strings.Builder
	b.WriteString("# Clarity\n*Binary prediction markets. Pool-share pricing. Every rule on-chain.*\n\n")
	b.WriteString("**" + u(uint64(len(markets))) + "** markets · **" + fmtGnot(totalVolume) + "** traded\n\n")
	if len(markets) == 0 {
		b.WriteString("No markets yet. Call `CreateMarket` to open the first one.\n")
		return b.String() + howItWorks()
	}
	t := now()
	for k := len(markets) - 1; k >= 0; k-- {
		m := markets[k]
		yes := m.YesBps()
		b.WriteString("### [" + m.Title + "](" + realmPath + ":market/" + u(m.ID) + ")\n")
		b.WriteString(bar(yes) + " **Yes " + pct(yes) + "** · " + fmtGnot(m.Total()) + " volume · " + status(m, t) + "\n\n")
	}
	return b.String() + howItWorks()
}

func howItWorks() string {
	return "\n---\n### How it works\n" +
		"1. Stake GNOT on **Yes** or **No** before the market ends.\n" +
		"2. All stakes form one pool. Odds = each side's share of the pool.\n" +
		"3. The resolver records the outcome after the end time.\n" +
		"4. Winners split the whole pool pro rata. If nobody resolves within 7 days, everyone can reclaim their stake.\n"
}

func renderMarket(m *Market) string {
	t := now()
	yes := m.YesBps()
	var b strings.Builder
	b.WriteString("# " + m.Title + "\n")
	if m.Category != "" {
		b.WriteString("`" + m.Category + "` · ")
	}
	b.WriteString(status(m, t) + "\n\n")
	if m.Description != "" {
		b.WriteString(m.Description + "\n\n")
	}
	if m.Note != "" {
		b.WriteString("> Creator note: " + m.Note + "\n\n")
	}
	b.WriteString("## Odds\n" + bar(yes) + "\n\n")
	b.WriteString("| | Pool | Implied |\n|---|---|---|\n")
	b.WriteString("| **Yes** | " + fmtGnot(m.YesPool) + " | " + pct(yes) + " |\n")
	b.WriteString("| **No** | " + fmtGnot(m.NoPool) + " | " + pct(odds.BPS-yes) + " |\n\n")
	b.WriteString("Volume " + fmtGnot(m.Total()) + " · " + u(m.Traders) + " traders\n\n")
	b.WriteString("## Rules\n")
	b.WriteString("- Ends: " + m.EndTime.UTC().Format("2006-01-02 15:04 UTC") + "\n")
	b.WriteString("- Resolver: `" + string(m.Resolver) + "`\n")
	b.WriteString("- Winners split the total pool pro rata (`stake × total pool ÷ winning pool`).\n")
	b.WriteString("- If unresolved 7 days after the end, every stake is refundable.\n")
	if m.Outcome != SideNone {
		b.WriteString("\n## Outcome: **" + strings.ToUpper(m.Outcome.String()) + "**\n")
	}
	b.WriteString("\n[← All markets](" + realmPath + ")")
	return b.String()
}

func renderUser(who address) string {
	var b strings.Builder
	b.WriteString("# Positions for `" + string(who) + "`\n\n")
	raw := userMarkets.Get(string(who))
	if raw == nil {
		b.WriteString("No positions yet.\n")
		return b.String()
	}
	b.WriteString("| Market | Yes | No | Status |\n|---|---|---|---|\n")
	t := now()
	ids := raw.([]uint64)
	for k := len(ids) - 1; k >= 0; k-- {
		m := markets[ids[k]-1]
		p := m.position(who)
		note := ""
		if p.Claimed {
			note = " (claimed)"
		}
		b.WriteString("| [" + m.Title + "](" + realmPath + ":market/" + u(m.ID) + ") | " +
			fmtGnot(p.Yes) + " | " + fmtGnot(p.No) + " | " + string(m.State(t)) + note + " |\n")
	}
	return b.String()
}

// ---------- Formatting ----------

func status(m *Market, t time.Time) string {
	switch m.State(t) {
	case StateOpen:
		return "Open · " + remaining(m.EndTime.Sub(t)) + " left"
	case StateAwaiting:
		return "Awaiting resolution"
	case StateResolved:
		return "Resolved: " + strings.ToUpper(m.Outcome.String())
	}
	return "Void · refunds available"
}

func remaining(d time.Duration) string {
	switch {
	case d >= 48*time.Hour:
		return strconv.Itoa(int(d/(24*time.Hour))) + "d"
	case d >= time.Hour:
		return strconv.Itoa(int(d/time.Hour)) + "h"
	}
	return strconv.Itoa(int(d/time.Minute)) + "m"
}

func bar(yesBps uint64) string {
	filled := int(yesBps / 1000) // 10 cells
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

func pct(bps uint64) string { return strconv.FormatUint(bps/100, 10) + "%" }

// fmtGnot formats ugnot as GNOT with up to 2 decimals.
func fmtGnot(ugnot uint64) string {
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000
	s := strconv.FormatUint(whole, 10)
	if frac > 0 {
		f := strconv.FormatUint(frac, 10)
		if frac < 10 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}
