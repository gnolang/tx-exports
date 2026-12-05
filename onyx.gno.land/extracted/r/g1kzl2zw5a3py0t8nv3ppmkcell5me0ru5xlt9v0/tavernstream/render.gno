package tavernstream

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1kzl2zw5a3py0t8nv3ppmkcell5me0ru5xlt9v0/streammath"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves a complete interactive gnoweb Markdown application directly from on-chain state.
//
// Supported paths:
//   - "" or "/"            : Treasury Overview, active streams & bounties summary
//   - "streams"            : Full vesting streams ledger
//   - "stream/<id>"        : Stream detail with ASCII progress bar & clickable Claim/Cancel txlinks
//   - "bounties"           : Full milestone bounty escrow ledger
//   - "bounty/<id>"        : Bounty detail with milestone status table, arbiter votes & txlinks
//   - "account/<g1addr>"   : Personal dashboard filtering streams & bounties by address
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}
	parts := strings.Split(clean, "/")
	switch parts[0] {
	case "streams":
		return renderStreamsList("")
	case "stream":
		if len(parts) < 2 {
			return "# TavernStream\n\nMissing stream ID. [Back to overview](:)"
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# TavernStream\n\nInvalid stream ID."
		}
		return renderStreamDetail(id)
	case "bounties":
		return renderBountiesList("")
	case "bounty":
		if len(parts) < 2 {
			return "# TavernStream\n\nMissing bounty ID. [Back to overview](:)"
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# TavernStream\n\nInvalid bounty ID."
		}
		return renderBountyDetail(id)
	case "account":
		if len(parts) < 2 {
			return "# TavernStream\n\nMissing account address."
		}
		return renderAccount(parts[1])
	default:
		return "# TavernStream — 404\n\nUnknown route `" + clean + "`. [Return Home](:)"
	}
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# TavernStream — Native GNOT Streaming Treasury & Milestone Escrow\n\n")
	sb.WriteString("> Built for the **Gnome Tavern Hackathon** on Gno.land (`onyx-1`). Zero-ABI native `ugnot` vesting streams, multi-milestone grant escrows, and deterministic 2-of-3 arbiter dispute resolution.\n\n")

	sb.WriteString("## Treasury Overview\n\n")
	sb.WriteString("| Metric | Value |\n|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| **Locked TVL** | `%s` (`%d ugnot`) |\n", streammath.FormatGNOT(totalLockedUgnot), totalLockedUgnot))
	sb.WriteString(ufmt.Sprintf("| **Total Disbursed** | `%s` |\n", streammath.FormatGNOT(totalDisbursedUgnot)))
	sb.WriteString(ufmt.Sprintf("| **Total Refunded** | `%s` |\n", streammath.FormatGNOT(totalRefundedUgnot)))
	sb.WriteString(ufmt.Sprintf("| **Vesting Streams** | `%d` |\n", streams.Size()))
	sb.WriteString(ufmt.Sprintf("| **Milestone Bounties** | `%d` |\n", bounties.Size()))
	sb.WriteString(ufmt.Sprintf("| **Disputes Resolved** | `%d` |\n\n", disputesResolved))

	createStreamURL := txlink.NewLink("CreateStream").SetSend("1000000ugnot").URL()
	createBountyURL := txlink.NewLink("CreateBounty").SetSend("1000000ugnot").URL()
	sb.WriteString("## Quick Actions\n\n")
	sb.WriteString(ufmt.Sprintf("- [Browse Streams](:streams) | [Browse Bounties](:bounties)\n"))
	sb.WriteString(ufmt.Sprintf("- [Create Streaming Grant](%s) | [Fund Milestone Bounty](%s)\n\n", createStreamURL, createBountyURL))

	sb.WriteString("## Recent Streams\n\n")
	sb.WriteString(renderStreamsTable("", 5))
	sb.WriteString("\n## Recent Milestone Bounties\n\n")
	sb.WriteString(renderBountiesTable("", 5))
	return sb.String()
}

func renderStreamsList(filterAddr string) string {
	var sb strings.Builder
	sb.WriteString("# TavernStream — Vesting Streams\n\n")
	sb.WriteString("[← Overview](:) | [Bounties](:bounties)\n\n")
	sb.WriteString(renderStreamsTable(filterAddr, 50))
	return sb.String()
}

func renderStreamsTable(filterAddr string, limit int) string {
	if streams.Size() == 0 {
		return "_No active streams yet._\n"
	}
	now := time.Now().Unix()
	var sb strings.Builder
	sb.WriteString("| ID | Title | Recipient | Total | Progress | Status |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	count := 0
	streams.ReverseIterate("", "", func(_ string, v any) bool {
		if count >= limit {
			return true
		}
		st := v.(*Stream)
		if filterAddr != "" && st.Sponsor.String() != filterAddr && st.Recipient.String() != filterAddr {
			return false
		}
		vested := st.Claimed
		if st.Status == StreamActive {
			vested = streammath.ComputeVested(st.TotalAmount, st.StartTime, st.CliffTime, st.EndTime, now)
		}
		bar := streammath.RenderProgressBar(vested, st.TotalAmount, 12)
		sb.WriteString(ufmt.Sprintf(
			"| [#%d](:stream/%d) | %s | `%s` | %s | `%s` | **%s** |\n",
			st.ID, st.ID, st.Title, shortAddr(st.Recipient), streammath.FormatGNOT(st.TotalAmount), bar, st.Status.String(),
		))
		count++
		return false
	})
	if count == 0 {
		return "_No matching streams._\n"
	}
	return sb.String()
}

func renderStreamDetail(streamID uint64) string {
	st, ok := streams.Get(parseUint64ID(streamID)).(*Stream)
	if !ok {
		return ufmt.Sprintf("# Stream #%d Not Found\n\n[← Back to Streams](:streams)", streamID)
	}
	now := time.Now().Unix()
	vested := st.Claimed
	claimable := int64(0)
	if st.Status == StreamActive {
		vested = streammath.ComputeVested(st.TotalAmount, st.StartTime, st.CliffTime, st.EndTime, now)
		claimable = streammath.ComputeClaimable(st.TotalAmount, st.Claimed, st.StartTime, st.CliffTime, st.EndTime, now)
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Stream #%d — %s\n\n", st.ID, st.Title))
	sb.WriteString("[← Overview](:) | [All Streams](:streams)\n\n")
	sb.WriteString(ufmt.Sprintf("**Vesting Progress:** `%s`\n\n", streammath.RenderProgressBar(vested, st.TotalAmount, 24)))
	sb.WriteString("| Field | Value |\n|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Status | **%s** |\n", st.Status.String()))
	sb.WriteString(ufmt.Sprintf("| Sponsor | [`%s`](:account/%s) |\n", st.Sponsor.String(), st.Sponsor.String()))
	sb.WriteString(ufmt.Sprintf("| Recipient | [`%s`](:account/%s) |\n", st.Recipient.String(), st.Recipient.String()))
	sb.WriteString(ufmt.Sprintf("| Total Funded | `%s` (`%d ugnot`) |\n", streammath.FormatGNOT(st.TotalAmount), st.TotalAmount))
	sb.WriteString(ufmt.Sprintf("| Vested | `%s` |\n", streammath.FormatGNOT(vested)))
	sb.WriteString(ufmt.Sprintf("| Claimed | `%s` |\n", streammath.FormatGNOT(st.Claimed)))
	sb.WriteString(ufmt.Sprintf("| Claimable Now | `%s` |\n", streammath.FormatGNOT(claimable)))
	sb.WriteString(ufmt.Sprintf("| Refunded | `%s` |\n", streammath.FormatGNOT(st.Refunded)))
	sb.WriteString(ufmt.Sprintf("| Cancelable | `%t` |\n", st.Cancelable))
	sb.WriteString(ufmt.Sprintf("| Schedule (Unix) | start=`%d`, cliff=`%d`, end=`%d` |\n\n", st.StartTime, st.CliffTime, st.EndTime))

	if st.Status == StreamActive {
		idStr := strconv.FormatUint(st.ID, 10)
		claimLink := txlink.NewLink("ClaimStream").AddArgs("streamID", idStr).URL()
		sb.WriteString(ufmt.Sprintf("- [Claim Vested GNOT](%s)\n", claimLink))
		if st.Cancelable {
			cancelLink := txlink.NewLink("CancelStream").AddArgs("streamID", idStr).URL()
			sb.WriteString(ufmt.Sprintf("- [Cancel Stream (Sponsor Only)](%s)\n", cancelLink))
		}
	}
	return sb.String()
}

func renderBountiesList(filterAddr string) string {
	var sb strings.Builder
	sb.WriteString("# TavernStream — Milestone Bounties\n\n")
	sb.WriteString("[← Overview](:) | [Streams](:streams)\n\n")
	sb.WriteString(renderBountiesTable(filterAddr, 50))
	return sb.String()
}

func renderBountiesTable(filterAddr string, limit int) string {
	if bounties.Size() == 0 {
		return "_No milestone bounties funded yet._\n"
	}
	var sb strings.Builder
	sb.WriteString("| ID | Title | Builder | Funded | Released | Milestones |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	count := 0
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		if count >= limit {
			return true
		}
		b := v.(*Bounty)
		if filterAddr != "" && !bountyInvolves(b, filterAddr) {
			return false
		}
		sb.WriteString(ufmt.Sprintf(
			"| [#%d](:bounty/%d) | %s | `%s` | %s | %s | `%d` |\n",
			b.ID, b.ID, b.Title, shortAddr(b.Builder),
			streammath.FormatGNOT(b.TotalFunded), streammath.FormatGNOT(b.TotalReleased), len(b.Milestones),
		))
		count++
		return false
	})
	if count == 0 {
		return "_No matching bounties._\n"
	}
	return sb.String()
}

func renderBountyDetail(bountyID uint64) string {
	b, ok := bounties.Get(parseUint64ID(bountyID)).(*Bounty)
	if !ok {
		return ufmt.Sprintf("# Bounty #%d Not Found\n\n[← Back to Bounties](:bounties)", bountyID)
	}
	idStr := strconv.FormatUint(b.ID, 10)

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Bounty #%d — %s\n\n", b.ID, b.Title))
	sb.WriteString("[← Overview](:) | [All Bounties](:bounties)\n\n")
	sb.WriteString("| Field | Value |\n|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Sponsor | [`%s`](:account/%s) |\n", b.Sponsor.String(), b.Sponsor.String()))
	sb.WriteString(ufmt.Sprintf("| Builder | [`%s`](:account/%s) |\n", b.Builder.String(), b.Builder.String()))
	sb.WriteString(ufmt.Sprintf("| Arbiters (2-of-3) | `%s`, `%s`, `%s` |\n", shortAddr(b.Arbiters[0]), shortAddr(b.Arbiters[1]), shortAddr(b.Arbiters[2])))
	sb.WriteString(ufmt.Sprintf("| Funded / Released / Refunded | `%s` / `%s` / `%s` |\n",
		streammath.FormatGNOT(b.TotalFunded), streammath.FormatGNOT(b.TotalReleased), streammath.FormatGNOT(b.TotalRefunded)))
	sb.WriteString(ufmt.Sprintf("| Deadline (Unix) | `%d` |\n\n", b.Deadline))

	sb.WriteString("## Milestones\n\n")
	sb.WriteString("| # | Title | Amount | Status | Deliverable / Verdict | Action |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	for _, ms := range b.Milestones {
		idxStr := strconv.Itoa(ms.Index)
		note := ms.Deliverable
		if ms.Status == MilestoneResolved {
			note = ms.FinalVerdict.String()
		} else if ms.Status == MilestoneDisputed {
			note = "DISPUTE: " + ms.DisputeReason
		}
		if note == "" {
			note = "—"
		}
		action := "—"
		switch ms.Status {
		case MilestonePending:
			link := txlink.NewLink("SubmitMilestone").AddArgs("bountyID", idStr, "milestoneIdx", idxStr).URL()
			action = ufmt.Sprintf("[Submit](%s)", link)
		case MilestoneSubmitted:
			appLink := txlink.NewLink("ApproveMilestone").AddArgs("bountyID", idStr, "milestoneIdx", idxStr).URL()
			dispLink := txlink.NewLink("OpenDispute").AddArgs("bountyID", idStr, "milestoneIdx", idxStr).URL()
			action = ufmt.Sprintf("[Approve](%s) · [Dispute](%s)", appLink, dispLink)
		case MilestoneDisputed:
			v1 := txlink.NewLink("VoteDispute").AddArgs("bountyID", idStr, "milestoneIdx", idxStr, "verdictCode", "1").URL()
			v2 := txlink.NewLink("VoteDispute").AddArgs("bountyID", idStr, "milestoneIdx", idxStr, "verdictCode", "2").URL()
			v3 := txlink.NewLink("VoteDispute").AddArgs("bountyID", idStr, "milestoneIdx", idxStr, "verdictCode", "3").URL()
			action = ufmt.Sprintf("[Release](%s) · [Refund](%s) · [50/50](%s)", v1, v2, v3)
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %s | **%s** | %s | %s |\n",
			ms.Index, ms.Title, streammath.FormatGNOT(ms.Amount), ms.Status.String(), note, action))
	}
	return sb.String()
}

func renderAccount(addrStr string) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Account `%s`\n\n", addrStr))
	sb.WriteString("[← Overview](:)\n\n")
	sb.WriteString("## Streams\n\n")
	sb.WriteString(renderStreamsTable(addrStr, 50))
	sb.WriteString("\n## Bounties (Sponsor / Builder / Arbiter)\n\n")
	sb.WriteString(renderBountiesTable(addrStr, 50))
	return sb.String()
}

func bountyInvolves(b *Bounty, addrStr string) bool {
	if b.Sponsor.String() == addrStr || b.Builder.String() == addrStr {
		return true
	}
	for i := 0; i < ArbiterPanelSize; i++ {
		if b.Arbiters[i].String() == addrStr {
			return true
		}
	}
	return false
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
