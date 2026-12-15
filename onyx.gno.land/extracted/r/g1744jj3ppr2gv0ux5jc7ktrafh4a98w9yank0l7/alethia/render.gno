package alethia

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render renders the gnoweb Markdown UI for Alethia.
//
// Routes:
//   - "" or "/"              -> Overview dashboard & recent assertions
//   - "assertion/<id>"       -> Detailed view for a single assertion with txlink actions
func Render(path string) string {
	trimmed := strings.Trim(path, "/")
	if strings.HasPrefix(trimmed, "assertion/") {
		idStr := strings.TrimPrefix(trimmed, "assertion/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Alethia Oracle\n\nInvalid assertion ID.\n\n[Back to Dashboard](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia)"
		}
		return renderAssertionDetail(id)
	}
	return renderDashboard()
}

func renderDashboard() string {
	var sb strings.Builder

	sb.WriteString("# Alethia — Optimistic Oracle & Bonded Truth Layer\n\n")
	sb.WriteString("Trustless, bond-backed factual truth for Gno.land. Any realm can import `gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia` and call `GetTruth(id)`.\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Total Assertions | %d |\n", assertions.Size()))
	sb.WriteString(ufmt.Sprintf("| Open (Challenge Window) | %d |\n", totalOpen))
	sb.WriteString(ufmt.Sprintf("| Disputed (Arbiter Review) | %d |\n", totalDisputed))
	sb.WriteString(ufmt.Sprintf("| Settled | %d |\n", totalSettled))
	sb.WriteString(ufmt.Sprintf("| Total Value Bonded | %s |\n", alethia.FormatUgnot(totalBondedUgnot)))
	sb.WriteString(ufmt.Sprintf("| Minimum Bond | %s |\n", alethia.FormatUgnot(minBond)))
	sb.WriteString(ufmt.Sprintf("| Current Block Height | %d |\n", runtime.ChainHeight()))
	sb.WriteString(ufmt.Sprintf("| Arbiter | `%s` |\n\n", arbiter.String()))

	proposeURL := txlink.NewLink("AssertTruth").
		AddArgs("claim", "Example factual claim", "livenessBlocks", "100").
		SetSend(strconv.FormatInt(minBond, 10) + "ugnot").
		URL()
	sb.WriteString(ufmt.Sprintf("[Propose New Assertion (%s bond)](%s)\n\n", alethia.FormatUgnot(minBond), proposeURL))

	sb.WriteString("## Recent Assertions\n\n")
	if assertions.Size() == 0 {
		sb.WriteString("*No assertions proposed yet. Be the first to assert a claim.*\n")
		return sb.String()
	}

	sb.WriteString("| ID | Status | Claim | Bond | Expiry / Settled | Details |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")

	count := 0
	assertions.ReverseIterate("", "", func(key string, value interface{}) bool {
		a := value.(alethia.Assertion)
		heightInfo := ufmt.Sprintf("Exp #%d", a.ExpiryHeight)
		if a.Status == alethia.StatusSettled {
			heightInfo = ufmt.Sprintf("Settled #%d", a.SettledHeight)
		}
		claimPreview := a.Claim
		if len(claimPreview) > 64 {
			claimPreview = claimPreview[:61] + "..."
		}
		sb.WriteString(ufmt.Sprintf(
			"| #%d | **%s** | %s | %s | %s | [Inspect](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia:assertion/%d) |\n",
			a.ID,
			alethia.OutcomeBadge(a),
			claimPreview,
			alethia.FormatUgnot(a.Bond),
			heightInfo,
			a.ID,
		))
		count++
		return count >= 25
	})

	return sb.String()
}

func renderAssertionDetail(id uint64) string {
	a, ok := getAssertionMutable(id)
	if !ok {
		return ufmt.Sprintf("# Assertion #%d Not Found\n\n[Back to Dashboard](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia)", id)
	}

	var sb strings.Builder
	height := runtime.ChainHeight()

	sb.WriteString(ufmt.Sprintf("# Assertion #%d — **%s**\n\n", a.ID, alethia.OutcomeBadge(a)))
	sb.WriteString(ufmt.Sprintf("> %s\n\n", a.Claim))

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Status | **%s** |\n", a.Status.String()))
	sb.WriteString(ufmt.Sprintf("| Proposer | `%s` |\n", a.Proposer.String()))
	sb.WriteString(ufmt.Sprintf("| Proposer Bond | %s (%d ugnot) |\n", alethia.FormatUgnot(a.Bond), a.Bond))
	sb.WriteString(ufmt.Sprintf("| Created Height | %d |\n", a.CreatedHeight))
	sb.WriteString(ufmt.Sprintf("| Expiry Height | %d (Liveness: %d blocks) |\n", a.ExpiryHeight, a.LivenessBlocks))

	if a.Status == alethia.StatusOpen {
		remaining := a.ExpiryHeight - height
		if remaining > 0 {
			sb.WriteString(ufmt.Sprintf("| Challenge Window | %d blocks remaining |\n", remaining))
		} else {
			sb.WriteString("| Challenge Window | **Expired — Ready to Settle** |\n")
		}
	}

	if a.Disputer != "" {
		sb.WriteString(ufmt.Sprintf("| Disputer | `%s` |\n", a.Disputer.String()))
		sb.WriteString(ufmt.Sprintf("| Dispute Bond | %s (%d ugnot) |\n", alethia.FormatUgnot(a.DisputeBond), a.DisputeBond))
	}

	if a.Status == alethia.StatusSettled {
		sb.WriteString(ufmt.Sprintf("| Canonical Outcome | **%t** |\n", a.Outcome))
		sb.WriteString(ufmt.Sprintf("| Settled Height | %d |\n", a.SettledHeight))
	}

	sb.WriteString("\n## Actions\n\n")
	idStr := strconv.FormatUint(a.ID, 10)

	switch a.Status {
	case alethia.StatusOpen:
		if height < a.ExpiryHeight {
			disputeURL := txlink.NewLink("DisputeAssertion").
				AddArgs("id", idStr).
				SetSend(strconv.FormatInt(a.Bond, 10) + "ugnot").
				URL()
			sb.WriteString(ufmt.Sprintf("- [Dispute Assertion (Match %s Bond)](%s)\n", alethia.FormatUgnot(a.Bond), disputeURL))
		} else {
			settleURL := txlink.NewLink("SettleAssertion").
				AddArgs("id", idStr).
				URL()
			sb.WriteString(ufmt.Sprintf("- [Settle Assertion as TRUE](%s)\n", settleURL))
		}
	case alethia.StatusDisputed:
		resolveTrueURL := txlink.NewLink("ResolveDispute").
			AddArgs("id", idStr, "outcome", "true").
			URL()
		resolveFalseURL := txlink.NewLink("ResolveDispute").
			AddArgs("id", idStr, "outcome", "false").
			URL()
		sb.WriteString(ufmt.Sprintf("- Arbiter Only: [Resolve TRUE](%s) | [Resolve FALSE](%s)\n", resolveTrueURL, resolveFalseURL))
	case alethia.StatusSettled:
		sb.WriteString("*This assertion is finalized.*\n")
	}

	sb.WriteString("\n[← Back to Dashboard](/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia)\n")
	return sb.String()
}
