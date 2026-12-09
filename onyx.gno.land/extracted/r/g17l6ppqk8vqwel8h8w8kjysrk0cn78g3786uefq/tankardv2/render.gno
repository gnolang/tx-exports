package tankardv2

import (
	"strconv"
	"strings"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

func gnotText(u int64) string {
	whole := u / 1000000
	frac := (u % 1000000) / 10000
	s := strconv.FormatInt(frac+100, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + s + " GNOT"
}

var bars = []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}

// sparkline draws outcome idx's implied probability history in unicode.
func sparkline(mid uint64, idx int) string {
	h := history[mid]
	if len(h) < 2 {
		return ""
	}
	step := 1
	if len(h) > 40 {
		step = len(h) / 40
	}
	var b strings.Builder
	for i := 0; i < len(h); i += step {
		var total int64
		for _, p := range h[i].Pools {
			total += p
		}
		lvl := 0
		if total > 0 {
			lvl = int(h[i].Pools[idx] * 7 / total)
		}
		b.WriteString(bars[lvl])
	}
	return b.String()
}

func oddsBar(pct int64) string {
	n := int(pct / 1000) // pct is basis points
	if n > 10 {
		n = 10
	}
	return strings.Repeat("█", n) + strings.Repeat("░", 10-n)
}

// Render serves gnoweb: "" is the board, "market/<id>" a market page,
// "court" lists markets in settlement, "leaders" the forecaster board.
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "market/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "market/"), 10, 64)
		if err != nil || markets[id] == nil {
			return "# Not found\n\nNo such market. [Back to the board](./tankardv2)"
		}
		return renderMarket(id)
	case path == "court":
		return renderCourt()
	case path == "leaders":
		return renderLeaders()
	}
	return renderBoard()
}

func nav() string {
	return "[Board](./tankardv2) · [Court](./tankardv2:court) · [Leaders](./tankardv2:leaders)\n\n"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tankard: the Tavern Court\n\n")
	b.WriteString("Permissionless prediction markets that settle in public. Anyone opens a market, anyone proposes the result with a bond, anyone can dispute, and a market nobody settles voids and refunds.\n\n")
	b.WriteString(nav())
	b.WriteString("**" + strconv.Itoa(len(marketIDs)) + "** markets · **" + strconv.Itoa(len(allBettors)) + "** forecasters\n\n")
	for i := len(marketIDs) - 1; i >= 0; i-- {
		m := markets[marketIDs[i]]
		s := settles[m.ID]
		b.WriteString("### [#" + uitoa(m.ID) + " " + m.Question + "](./tankardv2:market/" + uitoa(m.ID) + ")\n")
		b.WriteString("`" + PhaseName(m, s) + "` · " + m.Category + " · pool " + gnotText(m.TotalPool()) + "\n\n")
		for j, o := range m.Outcomes {
			b.WriteString("- " + o.Name + " " + oddsBar(m.ImpliedProbBps(j)) + " " + m.OddsText(j) + " (" + m.MultiplierText(j) + ")\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderMarket(id uint64) string {
	m := markets[id]
	s := settles[id]
	var b strings.Builder
	b.WriteString("# " + m.Question + "\n\n" + nav())
	b.WriteString("Phase: **" + PhaseName(m, s) + "** · resolves on " + m.Source + " · created by `" + s.Creator.String() + "`\n\n")
	for j, o := range m.Outcomes {
		b.WriteString("### " + o.Name + "  " + m.OddsText(j) + "\n")
		b.WriteString(oddsBar(m.ImpliedProbBps(j)) + " pool " + gnotText(o.Pool) + " · pays " + m.MultiplierText(j) + "\n\n")
		if sp := sparkline(id, j); sp != "" {
			b.WriteString("`" + sp + "` odds history\n\n")
		}
	}
	b.WriteString("## Settlement\n\n")
	if s.ProposedAt > 0 {
		b.WriteString("- Proposed **" + m.Outcomes[s.ProposedOutcome].Name + "** by `" + s.Proposer.String() + "` (bond " + gnotText(s.ProposerBond) + "). " + s.ProposeNote + "\n")
	}
	if s.DisputedAt > 0 {
		b.WriteString("- Disputed for **" + m.Outcomes[s.DisputedOutcome].Name + "** by `" + s.Disputer.String() + "`. " + s.DisputeNote + "\n")
		if s.Ruling != "" {
			b.WriteString("- Court ruling: " + s.Ruling + "\n")
		}
	}
	if m.Status == pm.Resolved {
		b.WriteString("- Final: **" + m.Outcomes[m.WinningOutcome].Name + "**. " + m.ResolutionNote + "\n")
	}
	if m.Status == pm.Void {
		b.WriteString("- Void: " + m.ResolutionNote + "\n")
	}
	if s.ProposedAt == 0 && m.Status == pm.Open {
		b.WriteString("- Waiting for a proposal after the close.\n")
	}
	return b.String()
}

func renderCourt() string {
	var b strings.Builder
	b.WriteString("# The Tavern Court\n\n" + nav())
	n := 0
	for i := len(marketIDs) - 1; i >= 0; i-- {
		m := markets[marketIDs[i]]
		s := settles[m.ID]
		ph := PhaseName(m, s)
		if ph == "awaiting" || ph == "proposed" || ph == "finalizable" || ph == "disputed" {
			n++
			b.WriteString("- [#" + uitoa(m.ID) + " " + m.Question + "](./tankardv2:market/" + uitoa(m.ID) + ") `" + ph + "`\n")
		}
	}
	if n == 0 {
		b.WriteString("The court is quiet. Nothing is waiting to be settled.\n")
	}
	return b.String()
}

func renderLeaders() string {
	var b strings.Builder
	b.WriteString("# Sharpest regulars\n\n" + nav())
	for i, p := range Leaderboard(20) {
		b.WriteString(strconv.Itoa(i+1) + ". `" + p.Addr.String() + "` " + p.Title() + " · net " + itoa(p.Net) + " ugnot · " + strconv.Itoa(p.Won) + "W/" + strconv.Itoa(p.Lost) + "L\n")
	}
	return b.String()
}
