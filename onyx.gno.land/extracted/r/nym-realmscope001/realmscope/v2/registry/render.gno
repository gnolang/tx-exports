package registry

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const realmBasePath = "/r/nym-realmscope001/realmscope/v2/registry"

// Render serves a rich native gnoweb UI with interactive txlinks and zero raw-HTML stripping.
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if strings.HasPrefix(clean, "audit/") {
		idStr := strings.TrimPrefix(clean, "audit/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# RealmScope Audit Registry\n\nInvalid audit ID.\n\n[← Back to Registry](" + realmBasePath + ")"
		}
		return renderAuditDetail(id)
	}
	if strings.HasPrefix(clean, "badge/") {
		pkg := strings.TrimPrefix(clean, "badge/")
		return renderBadgePage(pkg)
	}
	if strings.HasPrefix(clean, "pkg/") {
		pkg := strings.TrimPrefix(clean, "pkg/")
		return renderPkgHistory(pkg)
	}
	return renderHome()
}

func renderHome() string {
	stats := GetStats()
	var b strings.Builder

	b.WriteString("# 🛡️ RealmScope — On-Chain Security & Blast-Radius Registry\n\n")
	b.WriteString("Verifiable static analysis attestations, dependency blast-radius scores, composable security shields (`RenderBadgeCard` + `RenderBadgeSVG`), and peer consensus for Gno.land Onyx Realms.\n\n")
	b.WriteString(ufmt.Sprintf(
		"**Total Audits:** `%d` | **Unique Realms:** `%d` | **Avg Score:** `%d/100` | **Avg Blast:** `%d%%` | **Endorsements:** `%d` | **Disputes:** `%d`\n\n",
		stats.TotalAudits,
		stats.UniqueRealms,
		stats.AverageScore,
		stats.AverageBlastScore,
		stats.TotalEndorsements,
		stats.TotalDisputes,
	))

	b.WriteString(ufmt.Sprintf(
		"[+ Submit New Audit via Adena](%s$help&func=SubmitAudit)\n\n---\n\n",
		realmBasePath,
	))

	b.WriteString("## Recent Verifiable Audits\n\n")
	recent := ListAudits(0, 20)
	if len(recent) == 0 {
		b.WriteString("_No audits submitted yet. Scan any Onyx realm with RealmScope and publish the first attestation!_\n")
		return b.String()
	}

	b.WriteString("| ID | Target Realm | Grade | Score | Blast Radius | Deps | Hash | Reviews |\n")
	b.WriteString("| :--- | :--- | :---: | :---: | :---: | :---: | :--- | :---: |\n")
	for _, r := range recent {
		dot := gradeStatusDot(r.Grade)
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:audit/%d) | [`%s`](%s:pkg/%s) | %s **%s** | `%d/100` | `%s (%d%%)` | `%d` | `%s` | 👍 %d · 🚩 %d |\n",
			r.ID,
			realmBasePath,
			r.ID,
			r.TargetPkg,
			realmBasePath,
			r.TargetPkg,
			dot,
			r.Grade,
			r.Score,
			r.BlastTier,
			r.BlastScore,
			r.DepCount,
			r.SourceHash,
			r.Endorsements,
			r.Disputes,
		))
	}

	return b.String()
}

func renderAuditDetail(id uint64) string {
	rec, ok := GetAudit(id)
	if !ok {
		return ufmt.Sprintf("# Audit #%d Not Found\n\n[← Back to Registry](%s)\n", id, realmBasePath)
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# 🛡️ Audit Attestation #%d — Grade %s (%d/100)\n\n", rec.ID, rec.Grade, rec.Score))
	b.WriteString(RenderBadgeCard(rec.TargetPkg) + "\n\n")
	b.WriteString(ufmt.Sprintf("- **Target Package:** [`%s`](%s:pkg/%s)\n", rec.TargetPkg, realmBasePath, rec.TargetPkg))
	b.WriteString(ufmt.Sprintf("- **Source Fingerprint (SHA-256 prefix):** `%s`\n", rec.SourceHash))
	b.WriteString(ufmt.Sprintf("- **Security Findings:** `%d` High/Critical · `%d` Medium\n", rec.HighCount, rec.MediumCount))
	b.WriteString(ufmt.Sprintf("- **Blast Radius:** `%s` (`%d%%` impact across `%d` dependencies)\n", rec.BlastTier, rec.BlastScore, rec.DepCount))
	b.WriteString(ufmt.Sprintf("- **Auditor:** `%s`\n", rec.Auditor.String()))
	b.WriteString(ufmt.Sprintf("- **Block Height:** `#%d`\n", rec.BlockHeight))
	b.WriteString(ufmt.Sprintf("- **Peer Consensus:** 👍 `%d` Endorsements · 🚩 `%d` Disputes\n\n", rec.Endorsements, rec.Disputes))
	b.WriteString("### Summary\n\n")
	b.WriteString("> " + rec.Summary + "\n\n")
	b.WriteString("### Embed This On-Chain Shield in Your Realm\n\n")
	b.WriteString("```go\n" + RenderBadgeEmbedSnippet(rec.TargetPkg) + "\n```\n\n")
	b.WriteString("### Actions (GnoConnect / Adena)\n\n")
	b.WriteString(ufmt.Sprintf(
		"[👍 Endorse Audit](%s$help&func=EndorseAudit&auditID=%d) | [🚩 Dispute Audit](%s$help&func=DisputeAudit&auditID=%d) | [🛡️ View SVG & Shield](%s:badge/%s) | [← All Audits](%s)\n",
		realmBasePath,
		rec.ID,
		realmBasePath,
		rec.ID,
		realmBasePath,
		rec.TargetPkg,
		realmBasePath,
	))
	return b.String()
}

func renderBadgePage(pkg string) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# 🛡️ On-Chain Security Shield: `%s`\n\n", pkg))
	b.WriteString(RenderBadgeCard(pkg) + "\n\n")
	b.WriteString("### Programmatic On-Chain SVG (`RenderBadgeSVG`)\n\n")
	b.WriteString("```xml\n" + RenderBadgeSVG(pkg) + "\n```\n\n")
	b.WriteString("### Embed in Any Gno Realm\n\n")
	b.WriteString("```go\n" + RenderBadgeEmbedSnippet(pkg) + "\n```\n\n")
	b.WriteString(ufmt.Sprintf("[View Audit History](%s:pkg/%s) | [← Back to Registry](%s)\n", realmBasePath, pkg, realmBasePath))
	return b.String()
}

func renderPkgHistory(pkg string) string {
	history := GetAuditHistoryForPkg(pkg, 20)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Audit History: `%s`\n\n", pkg))
	b.WriteString(RenderBadgeCard(pkg) + "\n\n")
	if len(history) == 0 {
		b.WriteString("_No audit attestations recorded for this package yet._\n\n")
		b.WriteString(ufmt.Sprintf("[← Back to Registry](%s)\n", realmBasePath))
		return b.String()
	}

	latest := history[0]
	b.WriteString(ufmt.Sprintf(
		"**Latest Grade:** `%s` (`%d/100`) | **Blast Radius:** `%s (%d%%)` | **Hash:** `%s`\n\n",
		latest.Grade,
		latest.Score,
		latest.BlastTier,
		latest.BlastScore,
		latest.SourceHash,
	))
	b.WriteString("| ID | Grade | Score | Blast | Hash | Block | Summary |\n")
	b.WriteString("| :--- | :---: | :---: | :---: | :--- | :---: | :--- |\n")
	for _, r := range history {
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:audit/%d) | **%s** | `%d` | `%s` | `%s` | `#%d` | %s |\n",
			r.ID,
			realmBasePath,
			r.ID,
			r.Grade,
			r.Score,
			r.BlastTier,
			r.SourceHash,
			r.BlockHeight,
			r.Summary,
		))
	}
	b.WriteString(ufmt.Sprintf("\n[← Back to Registry](%s)\n", realmBasePath))
	return b.String()
}
