package verirealm

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1fn6fz80eltpz8v054y3e468uz4llpgqx9w2x2m/verirealm/risk"
)

// Render serves a multi-page interactive gnoweb Markdown dashboard:
//   - ""                 -> Overview, Live Telemetry & Audited Realm Leaderboard
//   - "realm/<pkgpath>"  -> Detailed Realm Security Scorecard, Findings & Cross-Realm Guard
//   - "bounties"         -> Active ugnot Bug Bounty Escrow Vaults
//   - "auditors"         -> Proof-of-Security Contributor Leaderboard
//   - "rules"            -> Canonical v1.0.0-rc.0 (onyx-1) Security Taxonomy (GNO-01..GNO-08)
//   - "guide"            -> gnomcp AI Agent & Cross-Realm Composable Integration Guide
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	switch {
	case clean == "":
		return renderHome()
	case strings.HasPrefix(clean, "realm/"):
		return renderRealmDetail(strings.TrimPrefix(clean, "realm/"))
	case clean == "bounties":
		return renderBounties()
	case clean == "auditors":
		return renderAuditors()
	case clean == "rules":
		return renderRules()
	case clean == "guide":
		return renderGuide()
	default:
		return renderHome()
	}
}

func renderNav() string {
	return "[Overview](:) | [Bug Bounties](:bounties) | [Auditors](:auditors) | [v1.0 Security Rules](:rules) | [gnomcp & Guard Guide](:guide)\n\n---\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# VeriRealm — On-Chain Security Attestation & Bug Bounty Registry\n\n")
	b.WriteString("Composable security scorecards, peer-verified audits, and `ugnot` bug-bounty escrows for **Gno.land (`onyx-1`)** — queryable on-chain by DeFi/DAO realms and AI agents via **`gnomcp`**.\n\n")
	b.WriteString(renderNav())

	b.WriteString("## Protocol Telemetry\n\n")
	b.WriteString("| Audited Realms | Total Attestations | Active Bounty Pools | Escrowed Bounties | Paid Rewards | Auditors |\n")
	b.WriteString("|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString(ufmt.Sprintf(
		"| **%d** | **%d** | **%d** | **%s** | **%s** | **%d** |\n\n",
		latestByRealm.Size(),
		nextAuditID,
		bountiesByRealm.Size(),
		risk.FormatUGNOT(totalEscrowUGNOT),
		risk.FormatUGNOT(totalPaidUGNOT),
		auditorProfiles.Size(),
	))

	b.WriteString("## Audited Realms Leaderboard\n\n")
	if latestByRealm.Size() == 0 {
		b.WriteString("_No realm audits anchored yet. Call `SubmitAudit(...)` via `gnokey`, Adena, or `gnomcp`._\n\n")
	} else {
		b.WriteString("| Realm Path | Status Badge | C / H / M / L | Peer Consensus | Escrow Bounty |\n")
		b.WriteString("|---|---|---:|---:|---:|\n")
		count := 0
		latestByRealm.Iterate("", "", func(key string, val any) bool {
			if count >= 50 {
				return true
			}
			rec := val.(*AuditRecord)
			escrow := BountyBalance(rec.TargetPath)
			b.WriteString(ufmt.Sprintf(
				"| [`%s`](:realm/%s) | %s | %d / %d / %d / %d | +%d / -%d | %s |\n",
				rec.TargetPath,
				rec.TargetPath,
				risk.TrustBadge(rec.Score, rec.Grade),
				rec.Critical, rec.High, rec.Medium, rec.Low,
				rec.Endorsements, rec.Disputes,
				risk.FormatUGNOT(escrow),
			))
			count++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Composable Cross-Realm Security Guard\n\n")
	b.WriteString("Any DeFi, Treasury, or Governance realm on Gno.land can enforce live on-chain audit gates before calling an external contract:\n\n")
	b.WriteString("```go\nif !verirealm.IsTrusted(\"gno.land/r/target/protocol\", 85) {\n    panic(\"external realm failed VeriRealm trust gate\")\n}\n```\n")
	return b.String()
}

func renderRealmDetail(targetPath string) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Security Scorecard: `%s`\n\n", targetPath))
	b.WriteString(renderNav())

	raw := latestByRealm.Get(targetPath)
	if raw == nil {
		b.WriteString(ufmt.Sprintf("No on-chain audit recorded yet for `%s`.\n\n", targetPath))
		b.WriteString("Run the VeriRealm live static scanner or `gnomcp` security skill and call `SubmitAudit(...)`.\n")
		return b.String()
	}

	rec := raw.(*AuditRecord)
	b.WriteString(ufmt.Sprintf("**Status:** %s (Audit #%d at block `#%d`)\n\n", risk.TrustBadge(rec.Score, rec.Grade), rec.ID, rec.BlockHeight))
	b.WriteString(ufmt.Sprintf("- **Auditor:** `%s`\n", rec.Auditor.String()))
	b.WriteString(ufmt.Sprintf("- **Source Hash:** `%s`\n", rec.SourceHash))
	b.WriteString(ufmt.Sprintf("- **Findings:** Critical `%d` · High `%d` · Medium `%d` · Low `%d`\n", rec.Critical, rec.High, rec.Medium, rec.Low))
	b.WriteString(ufmt.Sprintf("- **Triggered Rules:** `%s`\n", rec.RulesTriggered))
	b.WriteString(ufmt.Sprintf("- **Peer Consensus:** `%d` endorsements · `%d` disputes\n", rec.Endorsements, rec.Disputes))
	if rec.LastDispute != "" {
		b.WriteString(ufmt.Sprintf("- **Latest Dispute Note:** _%s_\n", rec.LastDispute))
	}
	b.WriteString(ufmt.Sprintf("- **Active Bug Bounty Escrow:** **%s**\n\n", risk.FormatUGNOT(BountyBalance(rec.TargetPath))))

	b.WriteString("## Audit Summary\n\n")
	b.WriteString("> " + rec.Summary + "\n\n")

	b.WriteString("## Drop-In Cross-Realm Guard\n\n")
	b.WriteString("```go\n")
	b.WriteString(ufmt.Sprintf("if !verirealm.IsTrusted(%q, 85) {\n    panic(\"blocked by VeriRealm trust policy\")\n}\n", rec.TargetPath))
	b.WriteString("```\n")
	return b.String()
}

func renderBounties() string {
	var b strings.Builder
	b.WriteString("# Active On-Chain `ugnot` Bug Bounty Escrows\n\n")
	b.WriteString(renderNav())

	if bountiesByRealm.Size() == 0 {
		b.WriteString("_No active bounty pools yet. Sponsors call `FundBounty(targetPath)` with attached `ugnot`._\n")
		return b.String()
	}

	b.WriteString("| Target Realm | Escrowed Balance | Total Paid | Payouts | Sponsor |\n")
	b.WriteString("|---|---:|---:|---:|---|\n")
	bountiesByRealm.Iterate("", "", func(_ string, val any) bool {
		p := val.(*BountyPool)
		b.WriteString(ufmt.Sprintf(
			"| [`%s`](:realm/%s) | **%s** | %s | %d | `%s` |\n",
			p.TargetPath,
			p.TargetPath,
			risk.FormatUGNOT(p.EscrowUGNOT),
			risk.FormatUGNOT(p.PaidUGNOT),
			p.PayoutCount,
			p.Sponsor.String(),
		))
		return false
	})
	return b.String()
}

func renderAuditors() string {
	var b strings.Builder
	b.WriteString("# Proof-of-Security Contributor Leaderboard\n\n")
	b.WriteString(renderNav())

	if auditorProfiles.Size() == 0 {
		b.WriteString("_No auditors registered yet._\n")
		return b.String()
	}

	b.WriteString("| Auditor Address | Audits | Peer Endorsements | Disputes | Bounties Earned |\n")
	b.WriteString("|---|---:|---:|---:|---:|\n")
	auditorProfiles.Iterate("", "", func(_ string, val any) bool {
		p := val.(*AuditorProfile)
		b.WriteString(ufmt.Sprintf(
			"| `%s` | %d | +%d | -%d | **%s** |\n",
			p.Address.String(),
			p.AuditsSubmitted,
			p.EndorsementsWon,
			p.DisputesReceived,
			risk.FormatUGNOT(p.EarnedUGNOT),
		))
		return false
	})
	return b.String()
}

func renderRules() string {
	var b strings.Builder
	b.WriteString("# Canonical Gno v1.0.0-rc.0 Security Rules (`GNO-01` – `GNO-08`)\n\n")
	b.WriteString(renderNav())
	b.WriteString("| Rule | Severity | Title | Mitigation |\n")
	b.WriteString("|---|---|---|---|\n")
	for _, r := range risk.CanonicalRules() {
		b.WriteString(ufmt.Sprintf("| `%s` | **%s** | %s | %s |\n", r.ID, r.Severity, r.Title, r.Mitigation))
	}
	return b.String()
}

func renderGuide() string {
	var b strings.Builder
	b.WriteString("# AI Agent (`gnomcp`) & Composable Realm Integration Guide\n\n")
	b.WriteString(renderNav())
	b.WriteString("1. **Fetch & Scan Any On-Chain Realm:** Use `gnomcp` or the live VeriRealm Explorer (`https://verirealm.tranduybaocloud2026.workers.dev`) to inspect `vm/qfile` source code against `GNO-01..GNO-08`.\n")
	b.WriteString("2. **Anchor Deterministic Attestation:** Call `SubmitAudit(targetPath, sourceHash, crit, high, med, low, rules, summary)` on `onyx-1`.\n")
	b.WriteString("3. **Fund Real `ugnot` Bug Bounties:** Call `FundBounty(targetPath)` with `-send 1000000ugnot` from a direct EOA (`AssertOriginCall` + `IsUserCall` enforced).\n")
	b.WriteString("4. **Gate External Calls Compositely:** Import this realm and check `IsTrusted(targetPath, 85)` before routing funds.\n")
	return b.String()
}
