package aegis

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const maxScoreboardRows = 50

// Render renders the Aegis Audit Registry home scoreboard (path == "") or an
// individual realm audit report card (path == "<realmPath>").
// Render is strictly read-only and never panics.
func Render(path string) string {
	trimmed := strings.TrimSpace(path)
	trimmed = strings.TrimPrefix(trimmed, "/")
	if trimmed == "" {
		return renderScoreboard()
	}
	return renderRealmReport(normalizeRealmPath(trimmed))
}

func renderScoreboard() string {
	var sb strings.Builder

	sb.WriteString("# Aegis On-Chain Audit Registry\n\n")
	sb.WriteString("Deterministic static-analysis attestations for Gno.land realms and packages.\n\n")
	sb.WriteString(ufmt.Sprintf(
		"**Audited Realms:** %d | **Total Attestations:** %d\n\n",
		latestByRealm.Size(),
		history.Size(),
	))

	if latestByRealm.Size() == 0 {
		sb.WriteString("_No audit attestations have been published yet._\n")
		return sb.String()
	}

	sb.WriteString("| Realm | Grade | Score | C/H/M/L | Auditor | Block | Endorsements/Disputes |\n")
	sb.WriteString("| --- | :---: | :---: | :---: | --- | ---: | :---: |\n")

	rendered := 0
	latestByRealm.Iterate("", "", func(key string, value any) bool {
		if rendered >= maxScoreboardRows {
			return true
		}
		att, ok := value.(*Attestation)
		if !ok || att == nil {
			return false
		}
		sb.WriteString(ufmt.Sprintf(
			"| [%s](/r/nym-aegis001/aegis:%s) | **%s** | %d/100 | %d/%d/%d/%d | `%s` | %d | +%d / -%d |\n",
			att.RealmPath,
			att.RealmPath,
			att.Grade,
			att.Score,
			att.Critical,
			att.High,
			att.Medium,
			att.Low,
			shortAddress(att.Auditor),
			att.BlockHeight,
			att.Endorsements,
			att.Disputes,
		))
		rendered++
		return rendered >= maxScoreboardRows
	})

	if latestByRealm.Size() > maxScoreboardRows {
		sb.WriteString(ufmt.Sprintf(
			"\n_Showing first %d of %d audited realms._\n",
			maxScoreboardRows,
			latestByRealm.Size(),
		))
	}

	return sb.String()
}

func renderRealmReport(realmPath string) string {
	att := getLatestAttestation(realmPath)
	if att == nil {
		var sb strings.Builder
		sb.WriteString("# Aegis Audit Report\n\n")
		sb.WriteString(ufmt.Sprintf("No attestation found for `%s`.\n\n", realmPath))
		sb.WriteString("[Back to Aegis Scoreboard](/r/nym-aegis001/aegis)\n")
		return sb.String()
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Aegis Audit Report: `%s`\n\n", att.RealmPath))
	sb.WriteString(ufmt.Sprintf(
		"> **Badge:** `Aegis %s` | **Grade:** **%s** | **Score:** **%d/100** | **Status:** %s\n\n",
		att.AegisVersion,
		att.Grade,
		att.Score,
		gradeLabel(att.Grade),
	))

	sb.WriteString("## Findings Summary\n\n")
	sb.WriteString("| Critical | High | Medium | Low | Info |\n")
	sb.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	sb.WriteString(ufmt.Sprintf(
		"| %d | %d | %d | %d | %d |\n\n",
		att.Critical,
		att.High,
		att.Medium,
		att.Low,
		att.Info,
	))

	sb.WriteString("## Attestation Metadata\n\n")
	sb.WriteString(ufmt.Sprintf("- **Attestation ID:** #%d\n", att.ID))
	sb.WriteString(ufmt.Sprintf("- **Realm Path:** `%s`\n", att.RealmPath))
	sb.WriteString(ufmt.Sprintf("- **Source SHA-256:** `%s`\n", att.SourceHash))
	sb.WriteString(ufmt.Sprintf("- **Auditor:** `%s`\n", att.Auditor.String()))
	sb.WriteString(ufmt.Sprintf("- **Block Height:** %d\n", att.BlockHeight))
	sb.WriteString(ufmt.Sprintf("- **Aegis Version:** `%s`\n", att.AegisVersion))
	sb.WriteString(ufmt.Sprintf("- **Community Signals:** %d endorsements / %d disputes\n\n", att.Endorsements, att.Disputes))

	sb.WriteString("[Back to Aegis Scoreboard](/r/nym-aegis001/aegis)\n")
	return sb.String()
}

func shortAddress(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func gradeLabel(grade string) string {
	switch grade {
	case "A":
		return "Strong Security Posture"
	case "B":
		return "Good Security Posture"
	case "C":
		return "Moderate Risk"
	case "D":
		return "Elevated Risk"
	default:
		return "Critical Risk"
	}
}
