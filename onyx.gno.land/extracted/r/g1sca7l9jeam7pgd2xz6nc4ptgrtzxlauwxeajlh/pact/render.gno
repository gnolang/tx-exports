package pact

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1sca7l9jeam7pgd2xz6nc4ptgrtzxlauwxeajlh/splitmath"
)

// Render serves both the native gnoweb Markdown interface and lightweight JSON
// endpoints ("api/pacts" and "api/pact/<id>") for external frontends via RPC.
func Render(path string) string {
	path = strings.Trim(path, "/")

	if path == "" {
		return renderHome()
	}
	if path == "api/pacts" {
		return renderAPIPacts()
	}
	if strings.HasPrefix(path, "api/pact/") {
		idStr := strings.TrimPrefix(path, "api/pact/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return `{"error":"invalid pact id"}`
		}
		val := pacts.Get(pactKey(id))
		if val == nil {
			return `{"error":"pact not found"}`
		}
		return marshalPactJSON(val.(*Pact))
	}
	if strings.HasPrefix(path, "p/") {
		idStr := strings.TrimPrefix(path, "p/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Pact\n\nInvalid pact ID.\n\n[← Back to all pacts](pact)"
		}
		val := pacts.Get(pactKey(id))
		if val == nil {
			return "# Pact\n\nPact #" + idStr + " not found.\n\n[← Back to all pacts](pact)"
		}
		return renderPactDetail(val.(*Pact))
	}

	return "# Pact\n\nUnknown route `" + path + "`.\n\n[← Back to Pact home](pact)"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Pact — Milestone Escrow & Team Split Vaults\n\n")
	sb.WriteString("Trustless on-chain milestone escrows on Gno.land with automatic basis-point team revenue splits, optional arbiter dispute resolution, and deadline timeout refunds.\n\n")

	createURL := txlink.NewLink("CreatePact").URL()
	sb.WriteString("**[+ Create New Pact](" + createURL + ")** | `API:` [api/pacts](pact:api/pacts)\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Total Pacts | Currently Locked | Total Released | Refunded | Settled Pacts |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- |\n")
	sb.WriteString("| " + strconv.Itoa(pacts.Size()) +
		" | " + formatGnot(totalLockedUgnot) +
		" | " + formatGnot(totalReleasedUgnot) +
		" | " + formatGnot(totalRefundedUgnot) +
		" | " + strconv.FormatUint(completedCount, 10) + " |\n\n")

	sb.WriteString("## Active & Recent Pacts\n\n")
	if pacts.Size() == 0 {
		sb.WriteString("_No pacts created yet. Click **Create New Pact** above to lock GNOT into your first multi-milestone split vault._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Status | Total | Released | Team Split | Milestones |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")

	pacts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Pact)
		idStr := strconv.FormatUint(p.ID, 10)
		sb.WriteString("| #" + idStr +
			" | [" + escapeMD(p.Title) + "](pact:p/" + idStr + ")" +
			" | **" + p.OverallStatus() + "**" +
			" | " + formatGnot(p.TotalUgnot) +
			" | " + formatGnot(p.ReleasedUgnot) +
			" | " + strconv.Itoa(len(p.Recipients)) + " members" +
			" | " + strconv.Itoa(len(p.Milestones)) + " |\n")
		return false
	})

	return sb.String()
}

func renderPactDetail(p *Pact) string {
	var sb strings.Builder
	idStr := strconv.FormatUint(p.ID, 10)

	sb.WriteString("[← All Pacts](pact) | [JSON](pact:api/pact/" + idStr + ")\n\n")
	sb.WriteString("# Pact #" + idStr + " — " + escapeMD(p.Title) + "\n\n")
	if p.Summary != "" {
		sb.WriteString(escapeMD(p.Summary) + "\n\n")
	}

	arbiterDisplay := "_None_"
	if p.Arbiter != "" {
		arbiterDisplay = "`" + p.Arbiter.String() + "`"
	}

	sb.WriteString("- **Status:** `" + p.OverallStatus() + "`\n")
	sb.WriteString("- **Client:** `" + p.Client.String() + "`\n")
	sb.WriteString("- **Arbiter:** " + arbiterDisplay + "\n")
	sb.WriteString("- **Escrow:** " + formatGnot(p.TotalUgnot) + " total · " + formatGnot(p.ReleasedUgnot) + " released · " + formatGnot(p.RemainingUgnot()) + " locked\n")
	sb.WriteString("- **Deadline (Unix):** `" + strconv.FormatInt(p.DeadlineUnix, 10) + "`\n\n")

	sb.WriteString("## Team Revenue Split\n\n")
	sb.WriteString("| Role | Address | Share |\n")
	sb.WriteString("| :--- | :--- | :--- |\n")
	for _, r := range p.Recipients {
		sb.WriteString("| " + escapeMD(r.Label) +
			" | `" + r.Address.String() + "`" +
			" | **" + splitmath.FormatBps(r.Bps) + "** (" + strconv.FormatInt(r.Bps, 10) + " bps) |\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## Milestones\n\n")
	sb.WriteString("| # | Deliverable | Amount | Status | Proof / Note | Actions |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i, m := range p.Milestones {
		idxStr := strconv.Itoa(i)
		note := "—"
		if m.ProofURL != "" {
			note = escapeMD(m.ProofURL)
		}
		if m.DisputeNote != "" {
			note = "Dispute: " + escapeMD(m.DisputeNote)
		}

		actions := "—"
		switch m.Status {
		case StatusFunded:
			subURL := txlink.NewLink("SubmitMilestone").AddArgs("pactID", idStr, "milestoneIdx", idxStr).URL()
			appURL := txlink.NewLink("ApproveMilestone").AddArgs("pactID", idStr, "milestoneIdx", idxStr).URL()
			refURL := txlink.NewLink("ClaimTimeoutRefund").AddArgs("pactID", idStr, "milestoneIdx", idxStr).URL()
			actions = "[Submit](" + subURL + ") · [Approve](" + appURL + ") · [Timeout Refund](" + refURL + ")"
		case StatusSubmitted:
			appURL := txlink.NewLink("ApproveMilestone").AddArgs("pactID", idStr, "milestoneIdx", idxStr).URL()
			actions = "[Approve & Split](" + appURL + ")"
			if p.Arbiter != "" {
				dispURL := txlink.NewLink("OpenDispute").AddArgs("pactID", idStr, "milestoneIdx", idxStr).URL()
				actions += " · [Dispute](" + dispURL + ")"
			}
		case StatusDisputed:
			relURL := txlink.NewLink("ResolveDispute").AddArgs("pactID", idStr, "milestoneIdx", idxStr, "releaseToTeam", "true").URL()
			refURL := txlink.NewLink("ResolveDispute").AddArgs("pactID", idStr, "milestoneIdx", idxStr, "releaseToTeam", "false").URL()
			actions = "[Arbiter: Release](" + relURL + ") · [Arbiter: Refund](" + refURL + ")"
		}

		sb.WriteString("| " + strconv.Itoa(i+1) +
			" | " + escapeMD(m.Title) +
			" | " + formatGnot(m.AmountUgnot) +
			" | **" + string(m.Status) + "**" +
			" | " + note +
			" | " + actions + " |\n")
	}

	return sb.String()
}

func renderAPIPacts() string {
	var sb strings.Builder
	sb.WriteString(`{"stats":{"totalPacts":`)
	sb.WriteString(strconv.Itoa(pacts.Size()))
	sb.WriteString(`,"lockedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalLockedUgnot, 10))
	sb.WriteString(`,"releasedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalReleasedUgnot, 10))
	sb.WriteString(`,"refundedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalRefundedUgnot, 10))
	sb.WriteString(`,"completedPacts":`)
	sb.WriteString(strconv.FormatUint(completedCount, 10))
	sb.WriteString(`},"pacts":[`)

	first := true
	pacts.ReverseIterate("", "", func(_ string, v any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(marshalPactJSON(v.(*Pact)))
		return false
	})

	sb.WriteString("]}")
	return sb.String()
}

func marshalPactJSON(p *Pact) string {
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(p.ID, 10))
	sb.WriteString(`,"title":` + jsonString(p.Title))
	sb.WriteString(`,"summary":` + jsonString(p.Summary))
	sb.WriteString(`,"status":` + jsonString(p.OverallStatus()))
	sb.WriteString(`,"client":` + jsonString(p.Client.String()))
	sb.WriteString(`,"arbiter":` + jsonString(p.Arbiter.String()))
	sb.WriteString(`,"totalUgnot":` + strconv.FormatInt(p.TotalUgnot, 10))
	sb.WriteString(`,"releasedUgnot":` + strconv.FormatInt(p.ReleasedUgnot, 10))
	sb.WriteString(`,"refundedUgnot":` + strconv.FormatInt(p.RefundedUgnot, 10))
	sb.WriteString(`,"createdAt":` + strconv.FormatInt(p.CreatedAt, 10))
	sb.WriteString(`,"deadlineUnix":` + strconv.FormatInt(p.DeadlineUnix, 10))
	sb.WriteString(`,"createdHeight":` + strconv.FormatInt(p.CreatedHeight, 10))

	sb.WriteString(`,"recipients":[`)
	for i, r := range p.Recipients {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"address":` + jsonString(r.Address.String()) +
			`,"bps":` + strconv.FormatInt(r.Bps, 10) +
			`,"label":` + jsonString(r.Label) + `}`)
	}
	sb.WriteString(`],"milestones":[`)
	for i, m := range p.Milestones {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"index":` + strconv.Itoa(i) +
			`,"title":` + jsonString(m.Title) +
			`,"amountUgnot":` + strconv.FormatInt(m.AmountUgnot, 10) +
			`,"status":` + jsonString(string(m.Status)) +
			`,"proofUrl":` + jsonString(m.ProofURL) +
			`,"disputeNote":` + jsonString(m.DisputeNote) +
			`,"updatedAt":` + strconv.FormatInt(m.UpdatedAt, 10) + `}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func jsonString(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteByte(' ')
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
	return sb.String()
}

func escapeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}
