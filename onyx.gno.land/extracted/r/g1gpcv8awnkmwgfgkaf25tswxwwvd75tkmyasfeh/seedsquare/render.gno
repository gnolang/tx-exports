package seedsquare

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/qfmath"
	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/svgchart"
)

// Render serves native gnoweb Markdown pages with embedded on-chain SVG analytics.
func Render(path string) string {
	if strings.HasPrefix(path, "round/") {
		idStr := strings.TrimPrefix(path, "round/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# SeedSquare\n\nInvalid round ID."
		}
		return renderRoundDetail(id)
	}
	return renderHub()
}

func renderHub() string {
	var b strings.Builder
	b.WriteString("# SeedSquare\n\n")
	b.WriteString("**Pairwise Anti-Collusion Quadratic Funding & Block-Height Conviction Protocol on Gno.land.**\n\n")
	b.WriteString("One whale donation triggers **0 matching**. Grassroots support across independent contributors unlocks the matching pool, while coordinated collusion rings are automatically penalized on-chain.\n\n")

	createURL := txlink.NewLink("CreateRound").SetSend("100000000ugnot").URL()
	b.WriteString("- Total Rounds: **" + strconv.FormatUint(nextRoundID, 10) + "** | Current Block: **" + strconv.FormatInt(runtime.ChainHeight(), 10) + "** | [Create Round](" + createURL + ")\n\n")

	if nextRoundID == 0 {
		b.WriteString("_No rounds created yet. Launch the first funding round via `CreateRound`._\n")
		return b.String()
	}

	b.WriteString("| Round | Mode | Pool (GNOT) | Blocks | Status | Inspect |\n")
	b.WriteString("| :--- | :--- | ---: | :--- | :--- | :--- |\n")
	for id := nextRoundID; id >= 1; id-- {
		r, ok := roundsByID.Get(idKey(id)).(*Round)
		if !ok {
			continue
		}
		modeLabel := "Pairwise QF"
		if r.Mode == qfmath.ModeStandardQF {
			modeLabel = "Standard QF"
		}
		b.WriteString("| " + svgchart.EscapeXML(r.Title) +
			" | " + modeLabel +
			" | " + formatGnot(r.MatchingPool) +
			" | " + strconv.FormatInt(r.StartBlock, 10) + "–" + strconv.FormatInt(r.EndBlock, 10) +
			" | " + r.Status.String() +
			" | [View Round](:round/" + strconv.FormatUint(r.ID, 10) + ") |\n")
	}
	return b.String()
}

func renderRoundDetail(roundID uint64) string {
	r, ok := roundsByID.Get(idKey(roundID)).(*Round)
	if !ok {
		return "# Round Not Found\n\n[Back to Hub](:)"
	}
	_, results, _, _ := previewRoundAllocation(r)

	matchedMap := make(map[uint64]int64, len(results))
	for _, res := range results {
		matchedMap[res.ProjectID] = res.MatchedAmount
	}

	var b strings.Builder
	b.WriteString("# " + svgchart.EscapeXML(r.Title) + "\n\n")
	b.WriteString(svgchart.EscapeXML(r.Description) + "\n\n")
	b.WriteString("**Status:** " + r.Status.String() +
		" | **Matching Pool:** " + formatGnot(r.MatchingPool) +
		" GNOT | **Blocks:** " + strconv.FormatInt(r.StartBlock, 10) + "–" + strconv.FormatInt(r.EndBlock, 10) +
		" (Now: " + strconv.FormatInt(runtime.ChainHeight(), 10) + ")\n\n")

	var bars []svgchart.BarItem
	for _, pid := range r.ProjectIDs {
		p := mustGetProject(pid)
		if !p.Approved {
			continue
		}
		m := p.MatchedAmount
		if r.Status == StatusOpen {
			m = matchedMap[p.ID]
		}
		bars = append(bars, svgchart.BarItem{
			Label:      p.Title,
			DirectVal:  p.DirectTotal,
			MatchedVal: m,
		})
	}

	chartTitle := r.Title + " — Live Allocation"
	chartSVG := svgchart.BarChart(chartTitle, bars, 720, "#09090B")
	b.WriteString(svgchart.FormatMarkdownEmbed("Round Allocation Chart", chartSVG) + "\n\n")

	b.WriteString("## Projects\n\n")
	b.WriteString("| Project | Donors | Direct (GNOT) | Est./Final Match | Action |\n")
	b.WriteString("| :--- | ---: | ---: | ---: | :--- |\n")

	ridStr := strconv.FormatUint(r.ID, 10)
	for _, pid := range r.ProjectIDs {
		p := mustGetProject(pid)
		pidStr := strconv.FormatUint(p.ID, 10)
		m := p.MatchedAmount
		if r.Status == StatusOpen {
			m = matchedMap[p.ID]
		}
		action := "_Pending Approval_"
		if p.Approved && r.Status == StatusOpen {
			link := txlink.NewLink("Contribute").AddArgs("roundID", ridStr, "projectID", pidStr).SetSend("1000000ugnot").URL()
			action = "[+1 GNOT](" + link + ")"
		} else if p.Approved && (r.Status == StatusFinalized || r.Status == StatusCompleted) && !p.Claimed {
			link := txlink.NewLink("ClaimPayout").AddArgs("roundID", ridStr, "projectID", pidStr).URL()
			action = "[Claim](" + link + ")"
		} else if p.Claimed {
			action = "Claimed"
		}
		b.WriteString("| " + svgchart.EscapeXML(p.Title) +
			" | " + strconv.Itoa(p.UniqueDonors) +
			" | " + formatGnot(p.DirectTotal) +
			" | " + formatGnot(m) +
			" | " + action + " |\n")
	}

	if r.Status == StatusOpen && runtime.ChainHeight() > r.EndBlock {
		finLink := txlink.NewLink("FinalizeRound").AddArgs("roundID", ridStr).URL()
		b.WriteString("\n[Finalize Round](" + finLink + ")\n")
	}
	b.WriteString("\n[Back to Rounds Hub](:)\n")
	return b.String()
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	tenths := (ugnot % 1_000_000) / 100_000
	if tenths < 0 {
		tenths = -tenths
	}
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(tenths, 10)
}
