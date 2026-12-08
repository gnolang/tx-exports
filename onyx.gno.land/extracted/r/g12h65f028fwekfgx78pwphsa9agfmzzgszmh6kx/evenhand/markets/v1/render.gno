package markets

import (
	"html"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/shares/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

const packagePath = "gno.land/r/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/markets/v1"
const courtPath = "gno.land/r/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/court/v1"

func marketPath() string { return strings.TrimPrefix(packagePath, "gno.land") }

func marketRoute(id uint64) string { return marketPath() + ":m/" + key(id) }

func phase(m *market, now int64) string {
	switch {
	case m.result != shares.Unresolved:
		return "Settled"
	case m.caseID != 0:
		return "Disputed"
	case m.proposed != 0 && now < m.challengeEnd:
		return "Challenge window"
	case m.proposed != 0 || (m.kind == KindJury && now >= m.closes+m.jury.propose):
		return "Awaiting finalization"
	case now >= m.closes:
		return "Closed"
	default:
		return "Open"
	}
}

func outcome(result int) string {
	switch result {
	case shares.ResYes:
		return "YES"
	case shares.ResNo:
		return "NO"
	case shares.ResInvalid:
		return "INVALID"
	default:
		return "Pending"
	}
}

func textLine(text string) string {
	// Escape layout syntax as well as HTML, and keep the text on one line.
	r := strings.NewReplacer("\\", "\\\\", "[", "\\[", "]", "\\]", "*", "\\*", "_", "\\_", "`", "\\`", "|", "\\|", "\n", " ", "\r", " ")
	return r.Replace(html.EscapeString(text))
}

func (m *market) orderedHistory() []pricePoint {
	if m.historyStart == 0 {
		return m.history
	}
	points := append([]pricePoint{}, m.history[m.historyStart:]...)
	return append(points, m.history[:m.historyStart]...)
}

func chart(m *market) string {
	canvas := svg.NewCanvas(600, 160).WithViewBox(0, 0, 600, 160)
	canvas.AddStyle(".trend", "stroke:#22796c;stroke-width:3;stroke-linejoin:round")
	canvas.AddStyle(".mid", "stroke:#b0aba1;stroke-dasharray:4 4")
	canvas.Append(svg.NewRectangle(0, 0, 600, 160, "#f3efe6"))
	canvas.Append(svg.NewPolyline("16,80 584,80", "none").WithClass("mid"))
	history := m.orderedHistory()
	if len(history) == 1 {
		history = []pricePoint{history[0], history[0]}
	}
	var points strings.Builder
	for i, point := range history {
		points.WriteString(ufmt.Sprintf("%d,%d ", 16+568*i/(len(history)-1), 144-int(point.bps)*128/10_000))
	}
	canvas.Append(svg.NewPolyline(points.String(), "none").WithClass("trend"))
	return canvas.Render("YES price from 0 to 100 percent, dashed at 50 percent")
}

func marketAction(label, fn, id string, args ...string) string {
	link := txlink.Realm(packagePath).Call(fn, append([]string{"id", id}, args...)...)
	return "[" + label + "](" + link + ")"
}

func percent(bps int64) string {
	decimal := strconv.FormatInt(bps%100+100, 10)
	return strconv.FormatInt(bps/100, 10) + "." + decimal[1:] + "%"
}

func (m *market) poolValue() int64 {
	bps := Probability(m.id)
	return (m.pool.X*bps + m.pool.Y*(10_000-bps)) / 10_000
}

func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if path == "about" {
		return "# How Evenhand works\n\nA market funds complete YES/NO share sets with ugnot. Its rules and settlement parameters are fixed when it opens. Fact markets use chain state. A disputed jury market publishes its sealed-vote procedure and the revealed reasons. Recusal applies to known addresses.\n\n[All markets](" + marketPath() + ")"
	}
	if strings.HasPrefix(path, "m/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "m/"), 10, 64)
		if err == nil && find(id) != nil {
			return renderMarket(get(id))
		}
	}
	return "# Market not found\n\n[Browse markets](" + marketPath() + ")"
}

func renderHome() string {
	var page strings.Builder
	page.WriteString("# Evenhand\n\nPrediction markets with fixed settlement rules and public jury reasons.\n\n")
	page.WriteString("[How it works](" + marketPath() + ":about) · [Court docket](" + strings.TrimPrefix(courtPath, "gno.land") + ")\n\n")
	page.WriteString("[Create a fact market](" + txlink.Realm(packagePath).Call("CreateFactMarket") +
		") · [Create a jury market](" + txlink.Realm(packagePath).Call("CreateJuryMarket") + ")\n\n## Latest markets\n\n")
	if marketCount == 0 {
		page.WriteString("No markets have been created.")
	}
	now := time.Now().Unix()
	for id := marketCount; id > 0 && marketCount-id < 20; id-- {
		m := get(id)
		price := "YES " + percent(Probability(id))
		if m.result != shares.Unresolved {
			price = outcome(m.result)
		}
		page.WriteString(ufmt.Sprintf("- [%s](%s) · %s · %s\n", textLine(m.question), marketRoute(id), phase(m, now), price))
	}
	return page.String()
}

func renderMarket(m *market) string {
	id := key(m.id)
	now := time.Now().Unix()
	var page strings.Builder
	page.WriteString("[All markets](" + marketPath() + ")\n\n# " + textLine(m.question) + "\n\n")
	page.WriteString("**" + phase(m, now) + "** · " + m.kindLabel() + " · Closes " + time.Unix(m.closes, 0).UTC().Format(time.RFC3339) + "\n\n")
	if m.result == shares.Unresolved {
		page.WriteString("**YES " + percent(Probability(m.id)) + "**\n\n")
	} else {
		page.WriteString("**Outcome " + outcome(m.result) + "**\n\n")
	}
	page.WriteString(chart(m) + "\n\n")
	if phase(m, now) == "Open" {
		page.WriteString(marketAction("Buy YES", "Buy", id, "side", "0", "minShares", "1") + " · " +
			marketAction("Buy NO", "Buy", id, "side", "1", "minShares", "1") + " · " +
			marketAction("Sell", "Sell", id) + " · " + marketAction("Merge pairs", "Merge", id) + "\n\n")
	}
	if m.result != shares.Unresolved {
		page.WriteString(marketAction("Redeem", "Redeem", id) + "\n\n")
	} else if m.kind == KindFact {
		if now < m.closes {
			page.WriteString(marketAction("Observe fact", "Observe", id) + "\n\n")
		} else {
			page.WriteString(marketAction("Finalize fact", "FinalizeFact", id) + "\n\n")
		}
	} else if now >= m.closes {
		switch {
		case m.proposed == 0 && now < m.closes+m.jury.propose:
			page.WriteString(marketAction("Propose outcome", "Propose", id) + "\n\n")
		case m.proposed != 0 && m.caseID == 0 && now < m.challengeEnd:
			page.WriteString(marketAction("Challenge proposal", "Dispute", id) + "\n\n")
		default:
			page.WriteString(marketAction("Finalize market", "FinalizeJury", id) + "\n\n")
		}
	}
	page.WriteString("## Settlement rules\n\n" + textLine(m.rules) + "\n\n")
	page.WriteString(m.settlementTerms() + "\n\nRules hash `" + m.rulesHash + "`\n\n")
	if m.proposed != 0 {
		page.WriteString("Proposed **" + outcome(m.proposed) + "** · " + textLine(m.reason) + "\n\n")
	}
	if m.caseID != 0 {
		page.WriteString("[Read court case " + key(m.caseID) + "](" + strings.TrimPrefix(courtPath, "gno.land") + ":case/" + key(m.caseID) + ")\n\n")
	}
	page.WriteString(ufmt.Sprintf("## Liquidity\n\nFunding **%d ugnot** · Pool value **%d ugnot** · Earned fees **%d ugnot**\n\nReleased to the creator **%d YES / %d NO**\n\n",
		m.funding, m.poolValue(), m.earnedFees, m.releasedYes, m.releasedNo))
	page.WriteString(marketAction("Withdraw creator fees", "WithdrawLP", id) + "\n")
	return page.String()
}

func (m *market) kindLabel() string {
	if m.kind == KindFact {
		return "Chain fact"
	}
	return "Jury market"
}

func (m *market) settlementTerms() string {
	if m.kind == KindJury {
		j := m.jury
		return ufmt.Sprintf("Each bond is %d ugnot. Quorum %d. Proposal / challenge / commit / reveal windows: %ds / %ds / %ds / %ds.",
			j.bond, j.quorum, j.propose, j.challenge, j.commit, j.reveal)
	}
	f := m.fact
	switch f.kind {
	case FactUsersAtLeast:
		return ufmt.Sprintf("The address registry must have at least %d stored address records, including records marked deleted.", f.threshold)
	case FactHeightAtLeast:
		return ufmt.Sprintf("A transaction must observe block height %d or higher before close.", f.threshold)
	case FactBalanceAtLeast:
		return ufmt.Sprintf("A transaction must observe at least %d ugnot in `%s` before close.", f.threshold, f.target)
	default:
		return "A transaction must observe a YES settlement on [market " + f.target + "](" +
			marketPath() + ":m/" + f.target + ") before close."
	}
}
