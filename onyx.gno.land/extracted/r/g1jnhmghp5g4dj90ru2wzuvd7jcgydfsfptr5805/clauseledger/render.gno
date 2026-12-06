package clauseledger

import (
	"strconv"
	"strings"

	"gno.land/p/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauses"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmBasePath = "/r/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauseledger"

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("agreement/{id}", renderAgreement)
	router.HandleFunc("party/{addr}", renderParty)
	router.HandleFunc("analyzer", renderAnalyzer)
	router.HandleFunc("json/{id}", renderAgreementJSON)
	router.HandleFunc("stats.json", renderStatsJSON)
}

// Render serves the interactive gnoweb interface for ClauseLedger.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	stats := ComputeStats()
	var b strings.Builder

	b.WriteString("# ClauseLedger — On-Chain Clause Risk Auditor & Milestone Escrow\n\n")
	b.WriteString("**Verifiable legal agreements on Gno.land** with deterministic 10-rule clause risk scoring, SHA-256 clause fingerprinting, native `ugnot` milestone escrow, and neutral arbiter dispute resolution.\n\n")

	b.WriteString(renderDashboardSVG(stats))
	b.WriteString("\n\n")

	b.WriteString("## Protocol Snapshot\n\n")
	b.WriteString("| Metric | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Total Agreements | **%d** |\n", stats.TotalAgreements))
	b.WriteString(ufmt.Sprintf("| Active Escrow Locked | **%d ugnot** |\n", stats.LockedEscrow))
	b.WriteString(ufmt.Sprintf("| Total Escrow Settled | **%d ugnot** |\n", stats.TotalSettled))
	b.WriteString(ufmt.Sprintf("| Status Breakdown | Draft: %d · Active: %d · Delivered: %d · Disputed: %d · Settled: %d · Cancelled: %d |\n",
		stats.DraftCount, stats.ActiveCount, stats.DeliveredCount, stats.DisputedCount, stats.CompletedCount, stats.CancelledCount))
	b.WriteString(ufmt.Sprintf("| High/Critical Risk Contracts | **%d** (Avg Risk Score: **%d/100**) |\n\n", stats.HighRiskCount, stats.AverageRiskScore))

	b.WriteString("## Quick Navigation & Actions\n\n")
	b.WriteString(ufmt.Sprintf("- [Create Agreement (gnoweb Tx)](%s?help&__func=CreateAgreement)\n", realmBasePath))
	b.WriteString(ufmt.Sprintf("- [Preview Clause Risk Audit](%s?help&__func=AuditPreviewJSON)\n", realmBasePath))
	b.WriteString(ufmt.Sprintf("- [Inspect 10-Rule On-Chain Clause Rulebook](%s:analyzer)\n", realmBasePath))
	b.WriteString(ufmt.Sprintf("- [Machine-Readable Protocol Stats JSON](%s:stats.json)\n\n", realmBasePath))

	b.WriteString("## On-Chain Agreements Registry\n\n")
	if agreements.Size() == 0 {
		b.WriteString(mdalert.New(mdalert.Type(mdalert.TypeInfo), "No agreements registered yet", "Use `CreateAgreement` via gnoweb or `gnokey maketx call` to publish the first audited milestone contract.", false).String())
		b.WriteString("\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| ID | Agreement Title | Risk | Status | Escrow (ugnot) | Client | Counterparty |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")

	// Render newest agreements first (reverse iterate AVL tree).
	agreements.ReverseIterate("", "", func(_ string, v any) bool {
		a := v.(*Agreement)
		titleCell := sanitize.TableCell(a.Title)
		b.WriteString(ufmt.Sprintf(
			"| [%s](%s:agreement/%s) | %s | **%s** (%d) | `%s` | %d | [%s](%s:party/%s) | [%s](%s:party/%s) |\n",
			a.ID, realmBasePath, a.ID,
			titleCell,
			string(a.Report.Grade), a.Report.Score,
			string(a.Status),
			a.EscrowUgnot,
			shortAddr(a.Client), realmBasePath, a.Client.String(),
			shortAddr(a.Counterparty), realmBasePath, a.Counterparty.String(),
		))
		return false
	})

	b.WriteString("\n---\n")
	b.WriteString("*Powered by reusable Gno library `gno.land/p/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauses` · Audited against Gno v1.8 Security Semantics (`cur.Previous().IsUserCall()` + CEI escrow transfers + `markdown/sanitize/v0`).*\n")
	res.Write(b.String())
}

func renderAgreement(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	agr := findAgreement(id)
	if agr == nil {
		res.Write(mdalert.New(mdalert.Type(mdalert.TypeWarning), "Agreement Not Found", "No agreement exists with ID `"+sanitize.InlineText(id)+"`.", false).String())
		return
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Back to ClauseLedger](%s) · [Raw JSON](%s:json/%s)\n\n", realmBasePath, realmBasePath, agr.ID))
	b.WriteString("# " + agr.ID + " — " + sanitize.InlineText(agr.Title) + "\n\n")

	b.WriteString(renderRiskGaugeSVG(agr))
	b.WriteString("\n\n")

	var alertType mdalert.Type = mdalert.Type(mdalert.TypeSuccess)
	switch agr.Report.Grade {
	case clauses.GradeCritical:
		alertType = mdalert.TypeCaution
	case clauses.GradeHigh:
		alertType = mdalert.Type(mdalert.TypeWarning)
	case clauses.GradeMedium:
		alertType = mdalert.Type(mdalert.TypeNote)
	}
	b.WriteString(mdalert.New(
		alertType,
		ufmt.Sprintf("Automated Clause Risk Grade: %s (%d/100)", string(agr.Report.Grade), agr.Report.Score),
		ufmt.Sprintf("%d risk pattern(s) detected across %d words. SHA-256 Fingerprint: `%s`",
			len(agr.Report.Findings), agr.Report.WordCount, agr.Report.DigestSHA256),
		false,
	).String())
	b.WriteString("\n\n")

	b.WriteString("## Contract Metadata\n\n")
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Status | `%s` |\n", string(agr.Status)))
	b.WriteString(ufmt.Sprintf("| Milestone | %s |\n", sanitize.TableCell(agr.MilestoneTitle)))
	b.WriteString(ufmt.Sprintf("| Client | [%s](%s:party/%s) |\n", agr.Client.String(), realmBasePath, agr.Client.String()))
	b.WriteString(ufmt.Sprintf("| Counterparty | [%s](%s:party/%s) |\n", agr.Counterparty.String(), realmBasePath, agr.Counterparty.String()))
	if agr.Arbiter != "" {
		b.WriteString(ufmt.Sprintf("| Neutral Arbiter | [%s](%s:party/%s) |\n", agr.Arbiter.String(), realmBasePath, agr.Arbiter.String()))
	} else {
		b.WriteString("| Neutral Arbiter | *None configured* |\n")
	}
	b.WriteString(ufmt.Sprintf("| Locked Escrow | **%d ugnot** (Released: %d · Refunded: %d) |\n", agr.EscrowUgnot, agr.ReleasedUgnot, agr.RefundedUgnot))
	b.WriteString(ufmt.Sprintf("| SHA-256 Digest | `%s` |\n", agr.Report.DigestSHA256))
	b.WriteString(ufmt.Sprintf("| Block Heights | Created: #%d · Signed: #%d · Delivered: #%d · Settled: #%d |\n\n",
		agr.CreatedHeight, agr.SignedHeight, agr.DeliveredHeight, agr.SettledHeight))

	if agr.DeliverableURI != "" {
		b.WriteString("## Submitted Deliverable\n\n")
		b.WriteString("- **Evidence URI:** `" + sanitize.InlineText(agr.DeliverableURI) + "`\n")
		b.WriteString("- **Summary:** " + sanitize.InlineText(agr.DeliverableNote) + "\n\n")
	}

	if agr.DisputeReason != "" {
		b.WriteString("## Dispute & Arbitration Record\n\n")
		b.WriteString("- **Dispute Reason:** " + sanitize.InlineText(agr.DisputeReason) + "\n")
		if agr.ArbiterRuling != "" {
			b.WriteString("- **Arbiter Ruling:** " + sanitize.InlineText(agr.ArbiterRuling) + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Clause Risk Findings\n\n")
	if len(agr.Report.Findings) == 0 {
		b.WriteString("No high-risk clauses detected against the 10-rule on-chain rulebook.\n\n")
	} else {
		b.WriteString("| Code | Pattern | Severity | Weight | Trigger | Recommended Fix |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, f := range agr.Report.Findings {
			b.WriteString(ufmt.Sprintf("| `%s` | %s | **%s** | +%d | `%s` | %s |\n",
				f.Code, f.Name, f.Severity, f.Weight, f.MatchedTerm, f.Remediation))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Sanitized Clause Text\n\n")
	b.WriteString(sanitize.Blockquote(agr.ClauseText))
	b.WriteString("\n\n")

	b.WriteString("## Available On-Chain Actions\n\n")
	switch agr.Status {
	case StatusDraft:
		b.WriteString(ufmt.Sprintf("- [Counterparty: Sign Agreement](%s?help&__func=SignAgreement&id=%s&expectedDigest=%s)\n", realmBasePath, agr.ID, agr.Report.DigestSHA256))
		b.WriteString(ufmt.Sprintf("- [Client: Fund Additional Escrow](%s?help&__func=FundEscrow&id=%s)\n", realmBasePath, agr.ID))
		b.WriteString(ufmt.Sprintf("- [Client: Cancel Draft & Refund](%s?help&__func=CancelDraft&id=%s)\n", realmBasePath, agr.ID))
	case StatusActive:
		b.WriteString(ufmt.Sprintf("- [Counterparty: Submit Deliverable](%s?help&__func=SubmitDeliverable&id=%s)\n", realmBasePath, agr.ID))
		b.WriteString(ufmt.Sprintf("- [Client: Fund Additional Escrow](%s?help&__func=FundEscrow&id=%s)\n", realmBasePath, agr.ID))
		b.WriteString(ufmt.Sprintf("- [Client: Release Escrow](%s?help&__func=ReleaseEscrow&id=%s)\n", realmBasePath, agr.ID))
		if agr.Arbiter != "" {
			b.WriteString(ufmt.Sprintf("- [Raise Dispute](%s?help&__func=RaiseDispute&id=%s)\n", realmBasePath, agr.ID))
		}
	case StatusDelivered:
		b.WriteString(ufmt.Sprintf("- [Client: Approve & Release Escrow](%s?help&__func=ReleaseEscrow&id=%s)\n", realmBasePath, agr.ID))
		if agr.Arbiter != "" {
			b.WriteString(ufmt.Sprintf("- [Raise Dispute](%s?help&__func=RaiseDispute&id=%s)\n", realmBasePath, agr.ID))
		}
	case StatusDisputed:
		b.WriteString(ufmt.Sprintf("- [Arbiter: Resolve Dispute](%s?help&__func=ResolveDispute&id=%s)\n", realmBasePath, agr.ID))
	default:
		b.WriteString("*This agreement has reached a terminal settled state.*\n")
	}

	b.WriteString("\n## Immutable On-Chain Audit Trail\n\n")
	b.WriteString("| Block | Action | Actor | Details |\n| --- | --- | --- | --- |\n")
	for _, ev := range agr.History {
		b.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | %s |\n",
			ev.Height, ev.Action, shortAddr(ev.Actor), sanitize.TableCell(ev.Note)))
	}

	res.Write(b.String())
}

func renderParty(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := strings.TrimSpace(req.GetVar("addr"))
	target := address(addrStr)
	if !target.IsValid() {
		res.Write(mdalert.New(mdalert.Type(mdalert.TypeWarning), "Invalid Address", "Address `"+sanitize.InlineText(addrStr)+"` is not a valid Gno address.", false).String())
		return
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Back to ClauseLedger](%s)\n\n", realmBasePath))
	b.WriteString("# Party Portfolio — `" + target.String() + "`\n\n")

	count := 0
	b.WriteString("| ID | Role | Title | Risk | Status | Escrow (ugnot) |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	agreements.ReverseIterate("", "", func(_ string, v any) bool {
		a := v.(*Agreement)
		role := ""
		switch target {
		case a.Client:
			role = "Client"
		case a.Counterparty:
			role = "Counterparty"
		case a.Arbiter:
			role = "Arbiter"
		}
		if role == "" {
			return false
		}
		count++
		b.WriteString(ufmt.Sprintf("| [%s](%s:agreement/%s) | **%s** | %s | %s (%d) | `%s` | %d |\n",
			a.ID, realmBasePath, a.ID, role, sanitize.TableCell(a.Title), string(a.Report.Grade), a.Report.Score, string(a.Status), a.EscrowUgnot))
		return false
	})

	if count == 0 {
		res.Write(ufmt.Sprintf("[← Back to ClauseLedger](%s)\n\nNo agreements found for `%s`.\n", realmBasePath, target.String()))
		return
	}
	res.Write(b.String())
}

func renderAnalyzer(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Back to ClauseLedger](%s)\n\n", realmBasePath))
	b.WriteString("# Deterministic On-Chain Clause Risk Rulebook\n\n")
	b.WriteString("Powered by reusable pure package `gno.land/p/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauses`. Any Gno realm can import `clauses.AnalyzeClause(text)` and `clauses.Fingerprint(text)`.\n\n")
	b.WriteString("| Code | Rule Name | Severity | Weight | Remediation Guidance |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, r := range clauses.Rulebook() {
		b.WriteString(ufmt.Sprintf("| `%s` | **%s** | %s | +%d | %s |\n", r.Code, r.Name, r.Severity, r.Weight, r.Remediation))
	}
	b.WriteString("\n**Grade Thresholds:** `0–14 = LOW` · `15–34 = MEDIUM` · `35–59 = HIGH` · `60–100 = CRITICAL`\n")
	res.Write(b.String())
}

func renderAgreementJSON(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(GetAgreementJSON(req.GetVar("id")))
}

func renderStatsJSON(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(StatsJSON())
}

func renderDashboardSVG(stats LedgerStats) string {
	c := svg.NewCanvas(680, 110)
	c.Append(
		svg.NewRectangle(0, 0, 680, 110, "#0F172A"),
		svg.NewRectangle(16, 16, 152, 78, "#1E293B"),
		svg.NewRectangle(182, 16, 152, 78, "#1E293B"),
		svg.NewRectangle(348, 16, 152, 78, "#1E293B"),
		svg.NewRectangle(514, 16, 150, 78, "#1E293B"),
		svg.NewText(28, 42, "AGREEMENTS", "#94A3B8"),
		svg.NewText(28, 76, strconv.Itoa(stats.TotalAgreements), "#F8FAFC"),
		svg.NewText(194, 42, "LOCKED UGNOT", "#94A3B8"),
		svg.NewText(194, 76, strconv.FormatInt(stats.LockedEscrow, 10), "#38BDF8"),
		svg.NewText(360, 42, "SETTLED UGNOT", "#94A3B8"),
		svg.NewText(360, 76, strconv.FormatInt(stats.TotalSettled, 10), "#34D399"),
		svg.NewText(526, 42, "AVG RISK / 100", "#94A3B8"),
		svg.NewText(526, 76, strconv.Itoa(stats.AverageRiskScore), "#FBBF24"),
	)
	return c.Render("ClauseLedger Protocol Metrics")
}

func renderRiskGaugeSVG(agr *Agreement) string {
	fill := "#22C55E"
	switch agr.Report.Grade {
	case clauses.GradeCritical:
		fill = "#EF4444"
	case clauses.GradeHigh:
		fill = "#F97316"
	case clauses.GradeMedium:
		fill = "#EAB308"
	}
	barW := (agr.Report.Score * 460) / 100
	if barW < 8 && agr.Report.Score > 0 {
		barW = 8
	}
	c := svg.NewCanvas(680, 76)
	c.Append(
		svg.NewRectangle(0, 0, 680, 76, "#0F172A"),
		svg.NewText(18, 28, "RISK SCORE: "+strconv.Itoa(agr.Report.Score)+"/100 ("+string(agr.Report.Grade)+")   STATUS: "+string(agr.Status), "#F8FAFC"),
		svg.NewRectangle(18, 42, 460, 18, "#334155"),
		svg.NewRectangle(18, 42, barW, 18, fill),
		svg.NewText(496, 56, "ESCROW: "+strconv.FormatInt(agr.EscrowUgnot, 10)+" ugnot", "#38BDF8"),
	)
	return c.Render("Clause Risk Gauge for " + agr.ID)
}
