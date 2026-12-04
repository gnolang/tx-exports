package tallypact

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render serves both human-readable gnoweb Markdown documents ("", "stats", "pact/<id>")
// and machine-readable JSON ("json/pacts", "json/pact/<id>") via vm/qrender.
func Render(path string) string {
	clean := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "stats" {
		return renderStats()
	}
	if clean == "json/pacts" {
		return renderJSONPacts()
	}
	if strings.HasPrefix(clean, "json/pact/") {
		idStr := strings.TrimPrefix(clean, "json/pact/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 || int(id) > len(pacts) {
			return `{"error":"pact_not_found"}`
		}
		return renderJSONPact(pacts[id-1])
	}
	if strings.HasPrefix(clean, "pact/") {
		idStr := strings.TrimPrefix(clean, "pact/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 || int(id) > len(pacts) {
			return "# Pact Not Found\n\nNo escrow pact exists with ID `" + escapeMD(idStr) + "`."
		}
		return renderPactDetail(pacts[id-1])
	}
	return "# TallyPact\n\nUnknown route `" + escapeMD(clean) + "`. Available routes: home (`/`), `stats`, `pact/<id>`, `json/pacts`, `json/pact/<id>`."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TallyPact — Verifiable Milestone Escrow & Quorum Arbiter\n\n")
	b.WriteString("Deterministic multi-milestone `ugnot` escrow on **Gno.land** with SHA-256 deliverable proofs, M-of-N arbiter quorum adjudication, block-height expiry protection, and native `v1.8.1` session-key spending guardrails.\n\n")
	b.WriteString("## Protocol Ledger\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| Active Chain Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n")
	b.WriteString("| Total Pacts Created | `" + strconv.Itoa(len(pacts)) + "` |\n")
	b.WriteString("| Currently Locked Escrow | `" + formatGnot(totalLocked) + "` (`" + strconv.FormatInt(totalLocked, 10) + " ugnot`) |\n")
	b.WriteString("| Cumulative Released to Contractors | `" + formatGnot(totalReleased) + "` |\n")
	b.WriteString("| Cumulative Refunded to Clients | `" + formatGnot(totalRefunded) + "` |\n")
	b.WriteString("| Disputes Opened / Settled | `" + strconv.FormatInt(disputesOpened, 10) + " / " + strconv.FormatInt(disputesSettled, 10) + "` |\n\n")

	b.WriteString("## Escrow Pacts\n\n")
	if len(pacts) == 0 {
		b.WriteString("_No pacts created yet. Call `CreatePact(...)` with `-send <sum>ugnot` to open the first escrow._\n")
		return b.String()
	}

	b.WriteString("| ID | Title | Deposit | Locked | Milestones | Quorum | Deadline Block | Inspect |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")
	for i := len(pacts) - 1; i >= 0; i-- {
		p := pacts[i]
		settled := 0
		for _, m := range p.Milestones {
			if m.Status.IsSettled() {
				settled++
			}
		}
		idStr := strconv.FormatUint(p.ID, 10)
		b.WriteString("| #" + idStr + " | " + escapeMD(p.Title) + " | " + formatGnot(p.TotalDepositUgnot) + " | " + formatGnot(p.RemainingLocked()) + " | " + strconv.Itoa(settled) + "/" + strconv.Itoa(len(p.Milestones)) + " | " + strconv.Itoa(p.Quorum) + "/" + strconv.Itoa(len(p.Arbiters)) + " | `" + strconv.FormatInt(p.DeadlineHeight, 10) + "` | [Audit](:pact/" + idStr + ") |\n")
	}
	b.WriteString("\n---\n[Protocol Stats](:stats) · [JSON Index](:json/pacts)\n")
	return b.String()
}

func renderPactDetail(p *Pact) string {
	var b strings.Builder
	idStr := strconv.FormatUint(p.ID, 10)
	b.WriteString("# Pact #" + idStr + ": " + escapeMD(p.Title) + "\n\n")
	if p.SpecSummary != "" {
		b.WriteString("> " + escapeMD(p.SpecSummary) + "\n\n")
	}
	b.WriteString("## Parties & Guardrails\n\n")
	b.WriteString("- **Client:** `" + p.Client.String() + "`\n")
	b.WriteString("- **Contractor:** `" + p.Contractor.String() + "`\n")
	b.WriteString("- **Deposit / Released / Refunded / Locked:** `" + formatGnot(p.TotalDepositUgnot) + "` / `" + formatGnot(p.ReleasedUgnot) + "` / `" + formatGnot(p.RefundedUgnot) + "` / `" + formatGnot(p.RemainingLocked()) + "`\n")
	b.WriteString("- **Session-Key Approval Cap:** `" + formatGnot(p.SessionApproveCap) + "` (`" + strconv.FormatInt(p.SessionApproveCap, 10) + " ugnot` — `0` means master key strictly required)\n")
	b.WriteString("- **Created / Deadline Block:** `" + strconv.FormatInt(p.CreatedHeight, 10) + "` / `" + strconv.FormatInt(p.DeadlineHeight, 10) + "` (current: `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "`)\n")
	b.WriteString("- **Arbiter Quorum:** `" + strconv.Itoa(p.Quorum) + " of " + strconv.Itoa(len(p.Arbiters)) + "`\n")
	if len(p.Arbiters) > 0 {
		for idx, arb := range p.Arbiters {
			b.WriteString("  - Arbiter " + strconv.Itoa(idx+1) + ": `" + arb.String() + "`\n")
		}
	}

	b.WriteString("\n## Milestones\n\n")
	b.WriteString("| # | Milestone | Amount | Status | SHA-256 Digest | Auth / Settlement |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, m := range p.Milestones {
		hashDisp := "—"
		if m.DeliverableHash != "" {
			hashDisp = "`" + m.DeliverableHash[:12] + "…" + m.DeliverableHash[56:] + "`"
		}
		note := m.SettlementNote
		if note == "" && m.SubmittedByKey != "" {
			note = "Submitted via " + m.SubmittedByKey
		}
		if note == "" {
			note = "Awaiting deliverable"
		}
		b.WriteString("| " + strconv.Itoa(m.Index) + " | " + escapeMD(m.Title) + " | " + formatGnot(m.AmountUgnot) + " | **" + m.Status.String() + "** | " + hashDisp + " | " + escapeMD(note) + " |\n")
	}

	for _, m := range p.Milestones {
		if m.DeliverableURI != "" || len(m.Votes) > 0 || m.DisputeReason != "" {
			b.WriteString("\n### Milestone " + strconv.Itoa(m.Index) + " Audit Log — " + escapeMD(m.Title) + "\n\n")
			if m.DeliverableURI != "" {
				b.WriteString("- **Artifact URI:** `" + escapeMD(m.DeliverableURI) + "`\n")
				b.WriteString("- **SHA-256:** `" + m.DeliverableHash + "`\n")
				b.WriteString("- **Submitted Block:** `" + strconv.FormatInt(m.SubmittedHeight, 10) + "` (`" + escapeMD(m.SubmittedByKey) + "`)\n")
				if m.SubmitNotes != "" {
					b.WriteString("- **Notes:** " + escapeMD(m.SubmitNotes) + "\n")
				}
			}
			if m.DisputeReason != "" {
				b.WriteString("- **Dispute Opened By:** `" + m.DisputeOpener.String() + "` — " + escapeMD(m.DisputeReason) + "\n")
			}
			if len(m.Votes) > 0 {
				b.WriteString("- **Arbiter Votes:**\n")
				for _, v := range m.Votes {
					side := "REFUND_CLIENT"
					if v.ReleaseToContractor {
						side = "RELEASE_CONTRACTOR"
					}
					b.WriteString("  - `" + v.Arbiter.String() + "` -> **" + side + "** (block `" + strconv.FormatInt(v.Height, 10) + "`): " + escapeMD(v.Rationale) + "\n")
				}
			}
		}
	}

	b.WriteString("\n---\n[Back to TallyPact Ledger](:) · [JSON View](:json/pact/" + idStr + ")\n")
	return b.String()
}

func renderStats() string {
	var b strings.Builder
	b.WriteString("# TallyPact Protocol Accounting\n\n")
	b.WriteString("- **Chain ID:** `" + runtime.ChainID() + "`\n")
	b.WriteString("- **Current Height:** `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "`\n")
	b.WriteString("- **Total Pacts:** `" + strconv.Itoa(len(pacts)) + "`\n")
	b.WriteString("- **Locked Escrow:** `" + strconv.FormatInt(totalLocked, 10) + " ugnot` (`" + formatGnot(totalLocked) + "`)\n")
	b.WriteString("- **Released:** `" + strconv.FormatInt(totalReleased, 10) + " ugnot` (`" + formatGnot(totalReleased) + "`)\n")
	b.WriteString("- **Refunded:** `" + strconv.FormatInt(totalRefunded, 10) + " ugnot` (`" + formatGnot(totalRefunded) + "`)\n")
	b.WriteString("- **Disputes Opened / Settled:** `" + strconv.FormatInt(disputesOpened, 10) + " / " + strconv.FormatInt(disputesSettled, 10) + "`\n")
	b.WriteString("\n[Back to Ledger](:)\n")
	return b.String()
}

func renderJSONPacts() string {
	var b strings.Builder
	b.WriteString(`{"chainId":"` + escapeJSON(runtime.ChainID()) + `","height":` + strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"totalPacts":` + strconv.Itoa(len(pacts)))
	b.WriteString(`,"totalLockedUgnot":` + strconv.FormatInt(totalLocked, 10))
	b.WriteString(`,"totalReleasedUgnot":` + strconv.FormatInt(totalReleased, 10))
	b.WriteString(`,"totalRefundedUgnot":` + strconv.FormatInt(totalRefunded, 10))
	b.WriteString(`,"disputesOpened":` + strconv.FormatInt(disputesOpened, 10))
	b.WriteString(`,"disputesSettled":` + strconv.FormatInt(disputesSettled, 10))
	b.WriteString(`,"pacts":[`)
	for i, p := range pacts {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(renderJSONPact(p))
	}
	b.WriteString("]}")
	return b.String()
}

func renderJSONPact(p *Pact) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10))
	b.WriteString(`,"title":"` + escapeJSON(p.Title) + `"`)
	b.WriteString(`,"specSummary":"` + escapeJSON(p.SpecSummary) + `"`)
	b.WriteString(`,"client":"` + escapeJSON(p.Client.String()) + `"`)
	b.WriteString(`,"contractor":"` + escapeJSON(p.Contractor.String()) + `"`)
	b.WriteString(`,"quorum":` + strconv.Itoa(p.Quorum))
	b.WriteString(`,"totalDepositUgnot":` + strconv.FormatInt(p.TotalDepositUgnot, 10))
	b.WriteString(`,"releasedUgnot":` + strconv.FormatInt(p.ReleasedUgnot, 10))
	b.WriteString(`,"refundedUgnot":` + strconv.FormatInt(p.RefundedUgnot, 10))
	b.WriteString(`,"remainingLockedUgnot":` + strconv.FormatInt(p.RemainingLocked(), 10))
	b.WriteString(`,"sessionApproveCapUgnot":` + strconv.FormatInt(p.SessionApproveCap, 10))
	b.WriteString(`,"createdHeight":` + strconv.FormatInt(p.CreatedHeight, 10))
	b.WriteString(`,"deadlineHeight":` + strconv.FormatInt(p.DeadlineHeight, 10))
	b.WriteString(`,"arbiters":[`)
	for i, a := range p.Arbiters {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`"` + escapeJSON(a.String()) + `"`)
	}
	b.WriteString(`],"milestones":[`)
	for i, m := range p.Milestones {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"index":` + strconv.Itoa(m.Index))
		b.WriteString(`,"title":"` + escapeJSON(m.Title) + `"`)
		b.WriteString(`,"amountUgnot":` + strconv.FormatInt(m.AmountUgnot, 10))
		b.WriteString(`,"status":"` + m.Status.String() + `"`)
		b.WriteString(`,"deliverableURI":"` + escapeJSON(m.DeliverableURI) + `"`)
		b.WriteString(`,"deliverableHash":"` + escapeJSON(m.DeliverableHash) + `"`)
		b.WriteString(`,"submitNotes":"` + escapeJSON(m.SubmitNotes) + `"`)
		b.WriteString(`,"submittedHeight":` + strconv.FormatInt(m.SubmittedHeight, 10))
		b.WriteString(`,"submittedByKey":"` + escapeJSON(m.SubmittedByKey) + `"`)
		b.WriteString(`,"disputeReason":"` + escapeJSON(m.DisputeReason) + `"`)
		b.WriteString(`,"disputeOpener":"` + escapeJSON(m.DisputeOpener.String()) + `"`)
		b.WriteString(`,"settledHeight":` + strconv.FormatInt(m.SettledHeight, 10))
		b.WriteString(`,"settlementNote":"` + escapeJSON(m.SettlementNote) + `"`)
		b.WriteString(`,"votes":[`)
		for vi, v := range m.Votes {
			if vi > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"arbiter":"` + escapeJSON(v.Arbiter.String()) + `"`)
			b.WriteString(`,"releaseToContractor":` + strconv.FormatBool(v.ReleaseToContractor))
			b.WriteString(`,"rationale":"` + escapeJSON(v.Rationale) + `"`)
			b.WriteString(`,"height":` + strconv.FormatInt(v.Height, 10) + `}`)
		}
		b.WriteString(`]}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac < 0 {
		frac = -frac
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	if fracStr == "" {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func escapeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", "")
	return s
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", "")
	s = strings.ReplaceAll(s, "\t", `\t`)
	return s
}
