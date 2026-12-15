package tranche

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranchemath"
)

const realmPath = "gno.land/r/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranche"

// Render serves native gnoweb pages:
//   - ""             -> Treasury overview, conservation invariant, grants table, recent ledger
//   - "grant/<id>"   -> Detailed grant schedule, milestone proofs, settlement & CLI guide
//   - "ledger"       -> Full immutable on-chain treasury event ledger
//   - "stats.json"   -> Machine-readable protocol telemetry JSON
//   - "grants.json"  -> Complete protocol state JSON for web explorers
func Render(path string) string {
	p := strings.Trim(strings.TrimSpace(path), "/")
	switch {
	case p == "":
		return renderHome()
	case p == "ledger":
		return renderLedger()
	case p == "stats.json":
		return QueryStatsJSON()
	case p == "grants.json":
		return QueryGrantsJSON()
	case strings.HasPrefix(p, "grant/"):
		idStr := strings.TrimPrefix(p, "grant/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Tranche\n\nInvalid grant ID `" + sanitizeInline(idStr, 32) + "`.\n\n[Back to Treasury](" + linkPath("") + ")\n"
		}
		g, ok := grantsByID[id]
		if !ok || g == nil {
			return "# Tranche\n\nGrant #" + idStr + " not found.\n\n[Back to Treasury](" + linkPath("") + ")\n"
		}
		return renderGrant(g)
	default:
		return "# Tranche\n\nUnknown path `" + sanitizeInline(p, 64) + "`.\n\n[Back to Treasury](" + linkPath("") + ")\n"
	}
}

func linkPath(sub string) string {
	base := "/r/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranche"
	if sub == "" {
		return base
	}
	return base + ":" + sub
}

func renderHome() string {
	now := runtime.ChainHeight()
	solventStr := "VERIFIED (100% backed)"
	if !VerifyConservation() {
		solventStr = "MISMATCH"
	}
	activeCount := 0
	for _, id := range grantIDs {
		st := grantsByID[id].Status
		if st == StatusActive || st == StatusPaused || st == StatusDisputed {
			activeCount++
		}
	}

	var b strings.Builder
	b.WriteString("# Tranche — Programmable Grant & Milestone Treasury\n\n")
	b.WriteString("Hybrid continuous block-height streaming + SHA-256 milestone-gated escrow on Gno.land. ")
	b.WriteString("Built with zero external dependencies over pure composable math (`tranchemath`).\n\n")
	b.WriteString("[Full Audit Ledger](" + linkPath("ledger") + ") · [JSON Snapshot](" + linkPath("grants.json") + ")\n\n")

	b.WriteString("## Treasury Solvency & Telemetry\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString("| Chain / Block Height | `" + runtime.ChainID() + "` · #" + strconv.FormatInt(now, 10) + " |\n")
	b.WriteString("| Conservation Invariant | **" + solventStr + "** |\n")
	b.WriteString("| Total Grants (Active) | " + strconv.Itoa(len(grantIDs)) + " (" + strconv.Itoa(activeCount) + " live) |\n")
	b.WriteString("| Total Deposited | " + tranchemath.FormatUgnot(totalDeposited) + " |\n")
	b.WriteString("| Currently Locked Escrow | " + tranchemath.FormatUgnot(totalLocked()) + " |\n")
	b.WriteString("| Total Claimed by Builders | " + tranchemath.FormatUgnot(totalClaimed) + " |\n")
	b.WriteString("| Total Refunded to Sponsors | " + tranchemath.FormatUgnot(totalRefunded) + " |\n\n")

	b.WriteString("## Grants Directory\n\n")
	if len(grantIDs) == 0 {
		b.WriteString("_No grants funded yet. Call `CreateGrant` with attached `ugnot` to open the first treasury stream._\n\n")
	} else {
		b.WriteString("| ID | Grant | Status | Funded | Claimed | Progress |\n|---|---|---|---|---|---|\n")
		for i := len(grantIDs) - 1; i >= 0; i-- {
			g := grantsByID[grantIDs[i]]
			idStr := strconv.FormatUint(g.ID, 10)
			st := tranchemath.ComputeSettlement(
				g.Schedule,
				now,
				g.EffectivePausedBlocks(now),
				g.MilestonesTotal,
				g.MilestonesApproved,
				g.Claimed,
			)
			bar := tranchemath.RenderProgressBar(st.TotalEarned, g.TotalDeposited(), 12)
			b.WriteString("| [#" + idStr + "](" + linkPath("grant/"+idStr) + ") | " +
				g.Title + " | **" + g.Status + "** | " +
				tranchemath.FormatUgnot(g.TotalDeposited()) + " | " +
				tranchemath.FormatUgnot(g.Claimed) + " | `" + bar + "` |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent On-Chain Activity\n\n")
	if len(auditLog) == 0 {
		b.WriteString("_No events recorded yet._\n\n")
	} else {
		b.WriteString("| Block | Grant | Action | Actor | Amount | Note |\n|---|---|---|---|---|---|\n")
		start := len(auditLog) - 10
		if start < 0 {
			start = 0
		}
		for i := len(auditLog) - 1; i >= start; i-- {
			e := auditLog[i]
			gid := strconv.FormatUint(e.GrantID, 10)
			b.WriteString("| #" + strconv.FormatInt(e.Height, 10) +
				" | [#" + gid + "](" + linkPath("grant/"+gid) + ")" +
				" | `" + e.Action + "`" +
				" | `" + shortAddr(e.Actor) + "`" +
				" | " + tranchemath.FormatUgnot(e.Amount) +
				" | " + e.Note + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Quick CLI Interaction (`gnokey`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# Fund a 1.5 GNOT hybrid grant (0.5 GNOT linear stream + 1.0 GNOT across 2 milestones)\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPath + "\" -func CreateGrant \\\n")
	b.WriteString("  -args \"<RECIPIENT_ADDR>\" -args \"<ARBITER_OR_EMPTY>\" \\\n")
	b.WriteString("  -args \"Core SDK v1\" -args \"Public SDK + test suite\" \\\n")
	b.WriteString("  -args \"0\" -args \"0\" -args \"" + strconv.FormatInt(now+5000, 10) + "\" \\\n")
	b.WriteString("  -args \"500000\" -args \"Design Spec:400000;Mainnet Release:600000\" \\\n")
	b.WriteString("  -send \"1500000ugnot\" -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	b.WriteString("  -chainid " + runtime.ChainID() + " -broadcast <YOUR_KEY>\n")
	b.WriteString("```\n")
	return b.String()
}

func renderGrant(g *Grant) string {
	now := runtime.ChainHeight()
	idStr := strconv.FormatUint(g.ID, 10)
	st := tranchemath.ComputeSettlement(
		g.Schedule,
		now,
		g.EffectivePausedBlocks(now),
		g.MilestonesTotal,
		g.MilestonesApproved,
		g.Claimed,
	)
	claimable := st.ClaimableNow
	if g.Status == StatusCompleted || g.Status == StatusCancelled || g.Status == StatusResolved {
		claimable = 0
	}

	var b strings.Builder
	b.WriteString("# Grant #" + idStr + " — " + g.Title + "\n\n")
	if g.Summary != "" {
		b.WriteString(g.Summary + "\n\n")
	}
	b.WriteString("[Back to Treasury](" + linkPath("") + ") · [Full Audit Ledger](" + linkPath("ledger") + ")\n\n")

	arbiterStr := "_None (sponsor-only)_"
	if g.Arbiter != "" {
		arbiterStr = "`" + g.Arbiter.String() + "`"
	}

	b.WriteString("## Agreement & Settlement Breakdown\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Status | **" + g.Status + "** |\n")
	b.WriteString("| Sponsor | `" + g.Sponsor.String() + "` |\n")
	b.WriteString("| Recipient | `" + g.Recipient.String() + "` |\n")
	b.WriteString("| Arbiter | " + arbiterStr + " |\n")
	b.WriteString("| Schedule Window | Start #" + strconv.FormatInt(g.Schedule.StartHeight, 10) +
		" · Cliff #" + strconv.FormatInt(g.Schedule.CliffHeight, 10) +
		" · End #" + strconv.FormatInt(g.Schedule.EndHeight, 10) +
		" (Now #" + strconv.FormatInt(now, 10) + ") |\n")
	b.WriteString("| Paused Blocks | " + strconv.FormatInt(g.EffectivePausedBlocks(now), 10) + " |\n")
	b.WriteString("| Total Funded | **" + tranchemath.FormatUgnot(g.TotalDeposited()) + "** |\n")
	b.WriteString("| Stream Allocation (Vested) | " + tranchemath.FormatUgnot(g.Schedule.StreamAmount) +
		" (" + tranchemath.FormatUgnot(st.StreamVested) + " vested) |\n")
	b.WriteString("| Milestones Allocation (Approved) | " + tranchemath.FormatUgnot(g.MilestonesTotal) +
		" (" + tranchemath.FormatUgnot(g.MilestonesApproved) + " approved) |\n")
	b.WriteString("| Already Claimed | " + tranchemath.FormatUgnot(g.Claimed) + " |\n")
	b.WriteString("| Claimable Now | **" + tranchemath.FormatUgnot(claimable) + "** |\n")
	b.WriteString("| Refunded to Sponsor | " + tranchemath.FormatUgnot(g.Refunded) + " |\n")
	b.WriteString("| Remaining Locked Escrow | " + tranchemath.FormatUgnot(g.LockedBalance()) + " |\n")
	b.WriteString("| Overall Earned Progress | `" + tranchemath.RenderProgressBar(st.TotalEarned, g.TotalDeposited(), 20) + "` |\n\n")

	if g.DisputeReason != "" || g.RulingNote != "" {
		b.WriteString("## Dispute & Arbitration Record\n\n")
		if g.DisputeReason != "" {
			b.WriteString("- **Opened By:** `" + g.DisputeOpenedBy.String() + "`\n")
			b.WriteString("- **Reason:** " + g.DisputeReason + "\n")
		}
		if g.RulingNote != "" {
			b.WriteString("- **Final Arbiter Ruling:** " + g.RulingNote + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Milestones\n\n")
	if len(g.Milestones) == 0 {
		b.WriteString("_Pure linear stream grant (no discrete milestones)._\n\n")
	} else {
		b.WriteString("| # | Deliverable | Tranche | Status | SHA-256 Proof | Note |\n|---|---|---|---|---|---|\n")
		for i, m := range g.Milestones {
			proof := "—"
			if m.ProofHash != "" {
				proof = "`" + m.ProofHash[:16] + "...`"
			}
			note := m.ProofNote
			if note == "" {
				note = "—"
			}
			b.WriteString("| " + strconv.Itoa(i) +
				" | " + m.Title +
				" | " + tranchemath.FormatUgnot(m.Amount) +
				" | **" + m.Status + "**" +
				" | " + proof +
				" | " + note + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Actions for Grant #" + idStr + "\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# Recipient: submit SHA-256 proof for milestone 0\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPath + "\" -func SubmitProof -args \"" + idStr + "\" -args \"0\" -args \"<SHA256_HEX>\" -args \"Delivered\" -broadcast <RECIPIENT>\n\n")
	b.WriteString("# Sponsor or Arbiter: approve milestone 0\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPath + "\" -func ApproveMilestone -args \"" + idStr + "\" -args \"0\" -broadcast <SPONSOR>\n\n")
	b.WriteString("# Recipient: claim all vested + approved ugnot\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPath + "\" -func Claim -args \"" + idStr + "\" -broadcast <RECIPIENT>\n")
	b.WriteString("```\n")
	return b.String()
}

func renderLedger() string {
	var b strings.Builder
	b.WriteString("# Tranche — Immutable Treasury Audit Ledger\n\n")
	b.WriteString("[Back to Treasury](" + linkPath("") + ")\n\n")
	if len(auditLog) == 0 {
		b.WriteString("_No treasury events recorded yet._\n")
		return b.String()
	}
	b.WriteString("| Block | Grant | Action | Actor | Amount | Note |\n|---|---|---|---|---|---|\n")
	for i := len(auditLog) - 1; i >= 0; i-- {
		e := auditLog[i]
		gid := strconv.FormatUint(e.GrantID, 10)
		b.WriteString("| #" + strconv.FormatInt(e.Height, 10) +
			" | [#" + gid + "](" + linkPath("grant/"+gid) + ")" +
			" | `" + e.Action + "`" +
			" | `" + shortAddr(e.Actor) + "`" +
			" | " + tranchemath.FormatUgnot(e.Amount) +
			" | " + e.Note + " |\n")
	}
	return b.String()
}
