package bountyforge

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/bountymath"
	"gno.land/p/nt/seqid/v0"
)

// Render provides the native gnoweb Markdown dashboard (`""`), per-bounty
// audit view (`"bounty/<id>"`), and single-call RPC JSON snapshot (`"json"`).
func Render(path string) string {
	clean := strings.TrimSpace(path)
	if clean == "json" {
		return renderJSONSnapshot()
	}
	if strings.HasPrefix(clean, "bounty/") {
		idStr := strings.TrimPrefix(clean, "bounty/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 {
			return "# BountyForge\n\nInvalid bounty ID: `" + idStr + "`.\n"
		}
		return renderBountyDetail(id)
	}
	return renderDashboard()
}

func renderJSONSnapshot() string {
	var sb strings.Builder
	sb.WriteString(`{"realm":"`)
	sb.WriteString(realmPath)
	sb.WriteString(`","stats":`)
	sb.WriteString(GetStatsJSON())
	sb.WriteString(`,"bounties":`)
	sb.WriteString(ListBountiesJSON(0, DefaultPageLimit))
	sb.WriteByte('}')
	return sb.String()
}

func renderDashboard() string {
	vaultBal := VaultBalanceUgnot()
	solvent := vaultBal >= totalEscrowLiability
	solventLabel := "SOLVENT (100% Backed)"
	if !solvent {
		solventLabel = "DEFICIT ALERT"
	}

	var sb strings.Builder
	sb.WriteString("# BountyForge — Milestone Escrow, SHA-256 Proof Registry & M-of-N Arbiter Protocol\n\n")
	sb.WriteString("> Native `ugnot` milestone escrow with anti-phishing `cur.Previous()` auth, replay-proof SHA-256 deliverable anchoring, and Byzantine-tolerant zero-dust M-of-N arbiter dispute settlement on Gno.land (`onyx-1`).\n\n")

	sb.WriteString("## Vault & Protocol Telemetry\n\n")
	sb.WriteString("| Metric | Live On-Chain Value |\n")
	sb.WriteString("| --- | --- |\n")
	sb.WriteString("| Solvency Invariant (`vault >= liability`) | **" + solventLabel + "** |\n")
	sb.WriteString("| Vault Balance | `" + bountymath.FormatUgnot(vaultBal) + "` (`" + strconv.FormatInt(vaultBal, 10) + " ugnot`) |\n")
	sb.WriteString("| Active Escrow Liability | `" + bountymath.FormatUgnot(totalEscrowLiability) + "` |\n")
	sb.WriteString("| Cumulative Escrow Volume | `" + bountymath.FormatUgnot(totalVolumeUgnot) + "` |\n")
	sb.WriteString("| Paid to Contributors | `" + bountymath.FormatUgnot(totalPaidContributor) + "` |\n")
	sb.WriteString("| Refunded to Sponsors | `" + bountymath.FormatUgnot(totalRefundedSponsor) + "` |\n")
	sb.WriteString("| Arbiter Fees Distributed | `" + bountymath.FormatUgnot(totalArbiterFeesPaid) + "` |\n")
	sb.WriteString("| Bounties (Active / Total) | `" + strconv.FormatUint(activeBounties, 10) + " / " + strconv.FormatUint(totalBounties, 10) + "` |\n")
	sb.WriteString("| Anchored SHA-256 Proofs | `" + strconv.FormatUint(totalProofsAnchored, 10) + "` |\n")
	sb.WriteString("| Disputes (Active / Resolved / Total) | `" + strconv.FormatUint(activeDisputes, 10) + " / " + strconv.FormatUint(totalDisputesResolved, 10) + " / " + strconv.FormatUint(totalDisputesOpened, 10) + "` |\n\n")

	sb.WriteString("## On-Chain Bounties\n\n")
	if totalBounties == 0 {
		sb.WriteString("_No bounties escrowed yet. Call `CreateBounty` with `ugnot` to lock milestones._\n\n")
	} else {
		sb.WriteString("| ID | Title | Status | Total Escrow | Remaining | Milestones | Quorum | Detail |\n")
		sb.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")
		bountiesByID.ReverseIterateByOffset(0, 25, func(_ string, v any) bool {
			b := v.(*Bounty)
			done := 0
			for _, m := range b.Milestones {
				if m.Status == bountymath.MilestoneApproved || m.Status == bountymath.MilestoneResolved || m.Status == bountymath.MilestoneClawedBack {
					done++
				}
			}
			idStr := strconv.FormatUint(b.ID, 10)
			sb.WriteString("| #" + idStr + " | " + sanitizeMD(b.Title) + " | `" + b.Status + "` | `" +
				bountymath.FormatUgnot(b.TotalEscrow) + "` | `" + bountymath.FormatUgnot(b.RemainingEscrow) + "` | `" +
				strconv.Itoa(done) + "/" + strconv.Itoa(len(b.Milestones)) + "` | `" +
				strconv.Itoa(b.ArbiterThreshold) + "-of-" + strconv.Itoa(len(b.Arbiters)) + "` | [Inspect](bountyforge:bounty/" + idStr + ") |\n")
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## RPC & CLI Quickstart\n\n")
	sb.WriteString("- Full JSON snapshot: `vm/qrender` path `\"" + realmPath + ":json\"`\n")
	sb.WriteString("- Protocol stats: `vm/qeval` `\"" + realmPath + ".GetStatsJSON()\"`\n")
	sb.WriteString("- Proof registry lookup: `vm/qeval` `\"" + realmPath + ".LookupProofJSON(\\\"<sha256>\\\")\"`\n")
	return sb.String()
}

func renderBountyDetail(id uint64) string {
	raw := bountiesByID.Get(seqid.ID(id).String())
	if raw == nil {
		return "# BountyForge\n\nBounty `#" + strconv.FormatUint(id, 10) + "` not found.\n"
	}
	b := raw.(*Bounty)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString("# Bounty #" + strconv.FormatUint(b.ID, 10) + " — " + sanitizeMD(b.Title) + "\n\n")
	sb.WriteString("[Back to Dashboard](bountyforge)\n\n")
	sb.WriteString("- **Status:** `" + b.Status + "`\n")
	sb.WriteString("- **Sponsor:** `" + string(b.Sponsor) + "`\n")
	if b.Contributor != "" {
		sb.WriteString("- **Contributor:** `" + string(b.Contributor) + "`\n")
	} else {
		sb.WriteString("- **Contributor:** _Unclaimed_\n")
	}
	sb.WriteString("- **Spec SHA-256:** `" + b.SpecHash + "`\n")
	sb.WriteString("- **Escrow (Remaining / Total):** `" + bountymath.FormatUgnot(b.RemainingEscrow) + " / " + bountymath.FormatUgnot(b.TotalEscrow) + "`\n")
	sb.WriteString("- **Deadline (Unix):** `" + strconv.FormatInt(b.DeadlineUnix, 10) + "` (expired: `" + strconv.FormatBool(now >= b.DeadlineUnix) + "`)\n")
	sb.WriteString("- **Arbiter Panel (`" + strconv.Itoa(b.ArbiterThreshold) + "-of-" + strconv.Itoa(len(b.Arbiters)) + "`, Fee `" + strconv.FormatInt(b.ArbiterFeeBps, 10) + "` bps):**\n")
	for i, a := range b.Arbiters {
		sb.WriteString("  " + strconv.Itoa(i+1) + ". `" + string(a) + "`\n")
	}

	sb.WriteString("\n## Milestones & SHA-256 Proofs\n\n")
	sb.WriteString("| # | Amount | Status | Proof SHA-256 | Settlement Breakdown |\n")
	sb.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, m := range b.Milestones {
		proofCell := "_pending_"
		if m.ProofSHA256 != "" {
			proofCell = "`" + m.ProofSHA256[:16] + "...`"
		}
		settleCell := "—"
		if m.Status == bountymath.MilestoneApproved {
			settleCell = "Contributor `" + bountymath.FormatUgnot(m.ContributorPaid) + "`"
		} else if m.Status == bountymath.MilestoneResolved {
			settleCell = "Median `" + strconv.FormatInt(m.ResolvedContributorBps, 10) + "` bps: Contrib `" +
				bountymath.FormatUgnot(m.ContributorPaid) + "` · Sponsor `" +
				bountymath.FormatUgnot(m.SponsorRefunded) + "` · Arbiters `" +
				bountymath.FormatUgnot(m.ArbiterFeePaid) + "`"
		} else if m.Status == bountymath.MilestoneClawedBack {
			settleCell = "Clawed back `" + bountymath.FormatUgnot(m.SponsorRefunded) + "`"
		} else if m.Status == bountymath.MilestoneDisputed {
			settleCell = "Disputed (`" + strconv.Itoa(len(m.Votes)) + "/" + strconv.Itoa(b.ArbiterThreshold) + "` votes)"
		}
		sb.WriteString("| M" + strconv.Itoa(m.Index) + " | `" + bountymath.FormatUgnot(m.Amount) + "` | `" + m.Status + "` | " + proofCell + " | " + settleCell + " |\n")
	}
	return sb.String()
}

func sanitizeMD(s string) string {
	r := strings.ReplaceAll(s, "|", "/")
	r = strings.ReplaceAll(r, "\n", " ")
	r = strings.ReplaceAll(r, "\r", " ")
	return r
}
