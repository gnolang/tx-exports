package quorumvault

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmPath = "/r/g1at8xgwv0j3ada6rpvdhplsk7c5rrw027vqazgf/quorumvault"

// Render serves the interactive gnoweb Markdown UI for QuorumVault.
//
// Supported paths:
//   - ""            -> Protocol overview, TVL metrics, and vault directory
//   - "vault/<id>"  -> Detailed milestone tracker, quorum progress, and proof links
//   - "security"    -> On-chain security invariants and audit checklist
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")
	if path == "" {
		return renderHome()
	}
	if path == "security" {
		return renderSecurity()
	}
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# QuorumVault\n\nInvalid vault ID. [Back to overview](" + realmPath + ")\n"
		}
		return renderVault(id)
	}
	return "# QuorumVault\n\nPage not found. [Back to overview](" + realmPath + ")\n"
}

func renderHome() string {
	var b strings.Builder

	activeLocked := totalEscrowed - totalReleased - totalRefunded
	b.WriteString("# QuorumVault — On-Chain Milestone Escrow & Bounty Protocol\n\n")
	b.WriteString("Trust-minimized milestone escrow on Gno.land. Sponsors lock `ugnot` into discrete milestones, beneficiaries submit verifiable deliverable proofs, and M-of-N reviewer quorums atomically release payouts.\n\n")
	b.WriteString(ufmt.Sprintf("[Overview](%s) · [Security Invariants](%s:security)\n\n", realmPath, realmPath))

	b.WriteString("## Protocol Metrics\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Total Vaults | **%d** |\n", totalVaults))
	b.WriteString(ufmt.Sprintf("| Currently Locked | **%s** |\n", formatUgnot(activeLocked)))
	b.WriteString(ufmt.Sprintf("| Total Released to Builders | **%s** |\n", formatUgnot(totalReleased)))
	b.WriteString(ufmt.Sprintf("| Total Refunded | **%s** |\n\n", formatUgnot(totalRefunded)))

	b.WriteString("## Vault Directory\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults created yet. Create the first escrow vault using `gnokey maketx call`._\n\n")
	} else {
		b.WriteString("| ID | Title | Status | Quorum | Progress | Total |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		vaults.ReverseIterate("", "", func(_ string, val any) bool {
			v := val.(*Vault)
			done := countReleased(v)
			safeTitle := sanitize.InlineText(v.Title)
			b.WriteString(ufmt.Sprintf(
				"| [#%d](%s:vault/%d) | %s | `%s` | %d/%d | %d/%d milestones | %s |\n",
				v.ID, realmPath, v.ID, safeTitle, v.Status, v.Quorum, len(v.Reviewers), done, len(v.Milestones), formatUgnot(v.TotalAmount),
			))
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Quick Start (`gnokey`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# 1. Create a 2-milestone vault with 2-of-3 reviewer quorum (sending 500000ugnot)\n")
	b.WriteString("gnokey maketx call -pkgpath gno.land" + realmPath + " \\\n")
	b.WriteString("  -func CreateVault \\\n")
	b.WriteString("  -args 'Build Indexer' -args 'Milestone grant' -args '<beneficiary>' \\\n")
	b.WriteString("  -args '<rev1>,<rev2>,<rev3>' -args '2' \\\n")
	b.WriteString("  -args 'MVP Release|Mainnet Audit' -args '200000,300000' \\\n")
	b.WriteString("  -send 500000ugnot -gas-fee 1000000ugnot -gas-wanted 5000000 <key>\n")
	b.WriteString("```\n")

	return b.String()
}

func renderVault(vaultID uint64) string {
	var v *Vault
	vaults.Iterate("", "", func(_ string, val any) bool {
		cand := val.(*Vault)
		if cand.ID == vaultID {
			v = cand
			return true
		}
		return false
	})
	if v == nil {
		return ufmt.Sprintf("# Vault #%d Not Found\n\n[Back to overview](%s)\n", vaultID, realmPath)
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Vault #%d: %s\n\n", v.ID, sanitize.InlineText(v.Title)))
	b.WriteString(ufmt.Sprintf("[← Back to Overview](%s) · [Security Invariants](%s:security)\n\n", realmPath, realmPath))

	if v.Description != "" {
		b.WriteString(sanitize.InlineText(v.Description) + "\n\n")
	}

	b.WriteString("## Vault Parameters\n\n")
	b.WriteString("| Field | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Status | `%s` |\n", v.Status))
	b.WriteString(ufmt.Sprintf("| Sponsor | `%s` |\n", v.Sponsor.String()))
	b.WriteString(ufmt.Sprintf("| Beneficiary | `%s` |\n", v.Beneficiary.String()))
	b.WriteString(ufmt.Sprintf("| Quorum | **%d of %d reviewers** |\n", v.Quorum, len(v.Reviewers)))
	b.WriteString(ufmt.Sprintf("| Total Escrow | **%s** |\n", formatUgnot(v.TotalAmount)))
	b.WriteString(ufmt.Sprintf("| Released | **%s** |\n", formatUgnot(v.ReleasedAmount)))
	b.WriteString(ufmt.Sprintf("| Refunded | **%s** |\n\n", formatUgnot(v.RefundedAmount)))

	b.WriteString("## Milestones\n\n")
	b.WriteString("| # | Milestone | Amount | Status | Approvals | Deliverable Proof |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, m := range v.Milestones {
		proofCell := "_Not submitted_"
		if m.ProofURL != "" {
			proofCell = ufmt.Sprintf("%s — `%s`", sanitize.InlineText(m.Summary), sanitize.InlineText(m.ProofURL))
		}
		b.WriteString(ufmt.Sprintf(
			"| %d | %s | %s | `%s` | %d/%d | %s |\n",
			m.Index, sanitize.InlineText(m.Title), formatUgnot(m.Amount), m.Status, len(m.Approvals), v.Quorum, proofCell,
		))
	}
	b.WriteString("\n")

	b.WriteString("## Authorized Reviewers\n\n")
	for i, r := range v.Reviewers {
		b.WriteString(ufmt.Sprintf("%d. `%s`\n", i+1, r.String()))
	}

	return b.String()
}

func renderSecurity() string {
	var b strings.Builder
	b.WriteString("# QuorumVault — Gno Security Invariants\n\n")
	b.WriteString(ufmt.Sprintf("[← Back to Overview](%s)\n\n", realmPath))
	b.WriteString("QuorumVault is engineered against Gno-specific smart contract threat classes:\n\n")
	b.WriteString("1. **OriginSend EOA Guard (`cur.Previous().IsUserCall()`):** `CreateVault` rejects ephemeral `maketx run` or intermediary realm calls so origin-send envelopes cannot be consumed to drain pre-existing realm escrow.\n")
	b.WriteString("2. **O(1) Balance Verification (`banker.GetCoin`):** Checks single-denom `ugnot` balance directly instead of iterating `GetCoins`, preventing denom-spam out-of-gas attacks.\n")
	b.WriteString("3. **Effects Before Transfers:** Milestone status and protocol totals are finalized prior to `banker.SendCoins` disbursement.\n")
	b.WriteString("4. **No Mutable State Leaks:** Read functions return immutable value snapshots (`VaultSummary`), never pointers to internal `avl.Tree` or `*Vault` records.\n")
	b.WriteString("5. **Markdown Sanitization (`sanitize.InlineText`):** Every user-supplied title, description, summary, and URL rendered in `gnoweb` passes through `gno.land/p/nt/markdown/sanitize/v0`.\n")
	return b.String()
}

func countReleased(v *Vault) int {
	n := 0
	for _, m := range v.Milestones {
		if m.Status == MilestoneReleased {
			n++
		}
	}
	return n
}

func formatUgnot(amt int64) string {
	if amt >= 1_000_000 && amt%1_000_000 == 0 {
		return strconv.FormatInt(amt/1_000_000, 10) + " GNOT"
	}
	return strconv.FormatInt(amt, 10) + " ugnot"
}
