package idox_pools

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func PublishRiskMemo(
	cur realm,
	poolID uint64,
	agentID string,
	grade string,
	score int,
	summary string,
	reportHash string,
) int {
	p := getPool(poolID)
	if grade != "A" && grade != "B" && grade != "C" && grade != "D" {
		panic("grade must be A, B, C, or D")
	}
	if score < 0 || score > 100 {
		panic("score must be between 0 and 100")
	}
	if agentID == "" || summary == "" || len(summary) > 200 || reportHash == "" {
		panic("invalid risk memo fields")
	}

	memo := &RiskMemo{
		Analyst:        cur.Previous().Address(),
		AgentID:        agentID,
		Grade:          grade,
		Score:          score,
		Summary:        summary,
		ReportHash:     reportHash,
		PublishedBlock: runtime.ChainHeight(),
	}
	p.RiskMemos = append(p.RiskMemos, memo)

	chain.Emit(
		"risk_memo_published",
		"pool_id", strconv.FormatUint(poolID, 10),
		"agent_id", agentID,
		"grade", grade,
		"score", strconv.Itoa(score),
		"report_hash", reportHash,
	)
	return len(p.RiskMemos) - 1
}

func Render(path string) string {
	if path == "board/feed" {
		return renderBoardFeed()
	}
	if strings.HasPrefix(path, "pool/") {
		idStr := strings.TrimPrefix(path, "pool/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Invalid Pool ID\n"
		}
		return renderPoolDetail(getPool(id))
	}
	return renderJobBoard()
}

func statusLabel(s PoolStatus) string {
	switch s {
	case StatusActive:
		return "ACTIVE"
	case StatusClosed:
		return "CLOSED"
	case StatusCancelled:
		return "CANCELLED"
	default:
		return "SEEDING"
	}
}

func renderJobBoard() string {
	out := "# Idox v2 — Multi-Vertical Credit & RWA Facility Board\n\n"
	out += "_Universal milestone-gated credit facilities (construction, equipment, clean energy, trade finance & commercial credit)._\n\n"
	if pools.Size() == 0 {
		return out + "_No credit facilities posted yet._\n"
	}

	out += "| Facility | Class | Asset / Location ID | Status | Operator | Senior / Junior APR | Seeded / Target | Risk Memo |\n"
	out += "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n"
	pools.Iterate("", "", func(_ string, val any) bool {
		p := val.(*Pool)
		risk := "_Unrated_"
		if len(p.RiskMemos) > 0 {
			m := p.RiskMemos[len(p.RiskMemos)-1]
			risk = ufmt.Sprintf("**%s** (%d/100)", m.Grade, m.Score)
		}
		asset := p.Terms.AssetID
		if asset == "" {
			asset = p.Terms.LocationID
		}
		seeded := p.SeniorSeeded + p.JuniorSeeded
		target := p.Terms.SeniorTarget + p.Terms.JuniorTarget
		out += ufmt.Sprintf("| [#%d %s](:pool/%d) | `%s` | `%s` | **%s** | `%s` | %.1f%% / %.1f%% | %d / %d ugnot | %s |\n",
			p.ID, p.Terms.Title, p.ID, p.Terms.LoanClass, asset, statusLabel(p.Status),
			p.Terms.Contractor.String(),
			float64(p.Terms.SeniorYieldBps)/100.0, float64(p.Terms.JuniorYieldBps)/100.0,
			seeded, target, risk)
		return false
	})
	return out
}

func renderPoolDetail(p *Pool) string {
	asset := p.Terms.AssetID
	if asset == "" {
		asset = p.Terms.LocationID
	}
	out := ufmt.Sprintf("# Credit Facility #%d — %s\n\n", p.ID, p.Terms.Title)
	out += ufmt.Sprintf("- **Status:** %s | **Facility Class:** `%s` | **Asset / Location ID:** `%s`\n", statusLabel(p.Status), p.Terms.LoanClass, asset)
	out += ufmt.Sprintf("- **Sponsor / Borrower:** `%s` | **Operator / Contractor:** `%s`\n", p.Terms.Sponsor.String(), p.Terms.Contractor.String())
	out += ufmt.Sprintf("- **Principal:** %d ugnot + %d ugnot contingency sleeve (%d used)\n", p.Terms.BaseBudget, p.Terms.ContingencyCap, p.ContingencyUsed)
	out += ufmt.Sprintf("- **Tranches:** Senior %d/%d (%.1f%%) | Junior %d/%d (%.1f%%)\n",
		p.SeniorSeeded, p.Terms.SeniorTarget, float64(p.Terms.SeniorYieldBps)/100.0,
		p.JuniorSeeded, p.Terms.JuniorTarget, float64(p.Terms.JuniorYieldBps)/100.0)
	out += ufmt.Sprintf("- **$IDOX Perks:** Retainage %.2f%% (%d uidox bonded) | Fee Rebate %.2f%% (%d uidox burned)\n\n",
		float64(p.RetainageBps)/100.0, p.IdoxBondedUidox, float64(p.FeeRebateBps)/100.0, p.IdoxFeeBurnedUidox)

	out += "## Advisory Risk Memos (Gnosh.ai / Analysts)\n\n"
	if len(p.RiskMemos) == 0 {
		out += "_No risk memos published yet._\n"
	} else {
		for _, m := range p.RiskMemos {
			out += ufmt.Sprintf("- **%s (%d/100)** by `%s` (`%s`) — %s ([Report](%s))\n",
				m.Grade, m.Score, m.AgentID, m.Analyst.String(), m.Summary, m.ReportHash)
		}
	}
	return out
}

func renderBoardFeed() string {
	out := ""
	pools.Iterate("", "", func(_ string, val any) bool {
		p := val.(*Pool)
		asset := p.Terms.AssetID
		if asset == "" {
			asset = p.Terms.LocationID
		}
		out += ufmt.Sprintf("POOL|%d|%s|%s|%s|%s|%d|%d|%d|%d|%d\n",
			p.ID, statusLabel(p.Status), p.Terms.LoanClass, asset,
			p.Terms.Contractor.String(), p.Terms.BaseBudget, p.Terms.ContingencyCap,
			p.Terms.SeniorYieldBps, p.Terms.JuniorYieldBps, len(p.RiskMemos))
		return false
	})
	return out
}
