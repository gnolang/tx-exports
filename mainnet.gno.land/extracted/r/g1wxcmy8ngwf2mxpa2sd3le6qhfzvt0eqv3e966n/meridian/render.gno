package meridian

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1wxcmy8ngwf2mxpa2sd3le6qhfzvt0eqv3e966n/chartsvg"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmBasePath = "/r/g1wxcmy8ngwf2mxpa2sd3le6qhfzvt0eqv3e966n/meridian"

// Render serves Meridian's native gnoweb interface with inline base64 SVG
// probability charts, sanitized user content, and direct transaction links.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if strings.HasPrefix(clean, "market/") {
		idStr := strings.TrimPrefix(clean, "market/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound(clean)
		}
		m := getMarket(id)
		if m == nil {
			return renderNotFound(clean)
		}
		return renderMarket(m)
	}
	return renderNotFound(clean)
}

func renderHome() string {
	stats := GetStats()
	var sb strings.Builder

	sb.WriteString("# Meridian\n\n")
	sb.WriteString("Deterministic complete-set binary prediction markets with optimistic bond resolution on **Gno.land**.\n\n")

	sb.WriteString("<gno-columns>\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**Active Markets**\n\n### %d / %d\n", stats.OpenMarketCount, stats.MarketCount))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("<gno-columns-sep />\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**Total Volume**\n\n### %s GNOT\n", formatGnot(stats.TotalVolumeUgnot)))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("<gno-columns-sep />\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**Collateral Locked**\n\n### %s GNOT\n", formatGnot(stats.TotalCollateralUgnot)))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("## Live Markets\n\n")
	if markets.Size() == 0 {
		sb.WriteString("> [!INFO]\n> No markets created yet. Use `CreateMarket` to seed the first binary market.\n\n")
	} else {
		sb.WriteString("| # | Market | Category | YES / NO | Split | Volume | Status |\n")
		sb.WriteString("|---:|---|---|---:|---|---:|---|\n")
		markets.ReverseIterate("", "", func(_ string, v any) bool {
			m := v.(*Market)
			yesBps := m.Pool.ProbYesBps()
			yesPct := yesBps / 100
			noPct := 100 - yesPct
			bar := chartsvg.MarkdownImage("YES/NO split", chartsvg.SplitBar(yesBps, 110, 10))
			qSafe := safeTableText(m.Question)
			sb.WriteString(ufmt.Sprintf(
				"| %d | [%s](%s:market/%d) | `%s` | **%d%%** / %d%% | %s | %s GNOT | `%s` |\n",
				m.ID, qSafe, realmBasePath, m.ID, m.Category, yesPct, noPct, bar, formatGnot(m.VolumeUgnot), m.Status,
			))
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString(ufmt.Sprintf(
		"<gno-button href=\"%s$help&func=CreateMarket\" label=\"Create a Market\" />\n",
		realmBasePath,
	))
	return sb.String()
}

func renderMarket(m *Market) string {
	var sb strings.Builder
	yesBps := m.Pool.ProbYesBps()
	yesPct := yesBps / 100
	noPct := 100 - yesPct

	sb.WriteString(ufmt.Sprintf("[← Back to Meridian Markets](%s)\n\n", realmBasePath))
	sb.WriteString("# " + safeInlineText(m.Question) + "\n\n")
	sb.WriteString(ufmt.Sprintf("Category: `%s` · Status: `%s` · Closes: `%s`\n\n",
		m.Category, m.Status, formatUnix(m.CloseTime)))

	// Probability history SVG chart
	pts := make([]int64, len(m.History))
	for i, pt := range m.History {
		pts[i] = pt.YesProbBps
	}
	stroke := chartsvg.ColorYes
	if yesBps < 5000 {
		stroke = chartsvg.ColorNo
	}
	sparkSVG := chartsvg.Sparkline(pts, 520, 110, stroke)
	barSVG := chartsvg.SplitBar(yesBps, 520, 14)

	sb.WriteString(chartsvg.MarkdownImage("Probability trajectory", sparkSVG) + "\n\n")
	sb.WriteString(chartsvg.MarkdownImage("YES vs NO probability", barSVG) + "\n\n")

	sb.WriteString("<gno-columns>\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**YES Price**\n\n### %d%% (%s GNOT reserve)\n", yesPct, formatGnot(m.Pool.YesReserve)))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("<gno-columns-sep />\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**NO Price**\n\n### %d%% (%s GNOT reserve)\n", noPct, formatGnot(m.Pool.NoReserve)))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("<gno-columns-sep />\n")
	sb.WriteString("<gno-frame>\n")
	sb.WriteString(ufmt.Sprintf("**Volume / Collateral**\n\n### %s / %s GNOT\n", formatGnot(m.VolumeUgnot), formatGnot(m.CollateralUgnot)))
	sb.WriteString("</gno-frame>\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("## Resolution Criteria\n\n")
	sb.WriteString(safeBlockText(m.Criteria) + "\n\n")

	sb.WriteString("## Optimistic Resolution State\n\n")
	sb.WriteString(ufmt.Sprintf("- **Bond:** %s GNOT (`%d ugnot`)\n", formatGnot(m.ResolutionBond), m.ResolutionBond))
	sb.WriteString(ufmt.Sprintf("- **Challenge Window:** %d seconds\n", m.ChallengeWindowSec))
	sb.WriteString(ufmt.Sprintf("- **Creator:** %s\n", m.Creator.String()))
	if m.Proposer != "" {
		side := "NO"
		if m.ProposedYes {
			side = "YES"
		}
		sb.WriteString(ufmt.Sprintf("- **Proposed Outcome:** `%s` by %s at `%s`\n", side, m.Proposer.String(), formatUnix(m.ProposedAt)))
		sb.WriteString("- **Evidence:** " + safeInlineText(m.EvidenceURL) + "\n")
	}
	if m.Challenger != "" {
		sb.WriteString(ufmt.Sprintf("- **Disputed By:** %s\n", m.Challenger.String()))
		sb.WriteString("- **Counter-Evidence:** " + safeInlineText(m.ChallengeEvidenceURL) + "\n")
	}
	sb.WriteString("\n")

	// Direct transaction action buttons
	sb.WriteString("## Actions\n\n")
	if m.Status == StatusOpen {
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=Buy&marketID=%d&buyYes=true&minSharesOut=1\" label=\"Buy YES\" variant=\"success\" /> ",
			realmBasePath, m.ID,
		))
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=Buy&marketID=%d&buyYes=false&minSharesOut=1\" label=\"Buy NO\" variant=\"caution\" /> ",
			realmBasePath, m.ID,
		))
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=ProposeResolution&marketID=%d\" label=\"Propose Resolution\" variant=\"outline\" />\n",
			realmBasePath, m.ID,
		))
	} else if m.Status == StatusProposed {
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=DisputeResolution&marketID=%d\" label=\"Dispute Proposal\" variant=\"caution\" /> ",
			realmBasePath, m.ID,
		))
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=FinalizeResolution&marketID=%d\" label=\"Finalize Resolution\" variant=\"success\" />\n",
			realmBasePath, m.ID,
		))
	} else if isResolved(m.Status) {
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=Claim&marketID=%d\" label=\"Claim Winnings\" variant=\"success\" /> ",
			realmBasePath, m.ID,
		))
		sb.WriteString(ufmt.Sprintf(
			"<gno-button href=\"%s$help&func=WithdrawLiquidity&marketID=%d\" label=\"Withdraw LP\" variant=\"outline\" />\n",
			realmBasePath, m.ID,
		))
	}
	return sb.String()
}

func renderNotFound(path string) string {
	return ufmt.Sprintf("> [!WARNING]\n> Path `%s` was not found in Meridian.\n\n[← Back to Meridian Markets](%s)\n",
		safeInlineText(path), realmBasePath)
}

// Sanitize helpers: apply gno.land/p/nt/markdown/sanitize/v0 AND escape '$' so
// gnoweb's math extension never hijacks tickers or dollar signs in user text.
func safeInlineText(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", `\$`)
}

func safeTableText(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func safeBlockText(s string) string {
	return strings.ReplaceAll(sanitize.Block(s), "$", `\$`)
}

func formatGnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000 // 2 decimal places
	prefix := ""
	if neg {
		prefix = "-"
	}
	if frac < 10 {
		return ufmt.Sprintf("%s%d.0%d", prefix, whole, frac)
	}
	return ufmt.Sprintf("%s%d.%d", prefix, whole, frac)
}

func formatUnix(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04 UTC")
}
