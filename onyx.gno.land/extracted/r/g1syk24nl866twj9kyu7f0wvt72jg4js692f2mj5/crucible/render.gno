package crucible

import (
	"strconv"
	"strings"
)

// Render serves the native gnoweb interface for Crucible Arena:
//   - ""                     : Dashboard overview, attested realms, active bounties
//   - "realm/<pkgPath>"      : Realm Verification Passport + reproduce command
//   - "challenge/<id>"       : Escrowed invariant challenge detail & break log
//   - "leaderboard"          : Top invariant hunters & auditors
//   - "badge/<pkgPath>"      : Verification status summary + inline SVG badge
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "realm/"):
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	case strings.HasPrefix(path, "challenge/"):
		idStr := strings.TrimPrefix(path, "challenge/")
		id, err := strconv.ParseInt(idStr, 10, 64)
		if err != nil {
			return "# Crucible Arena\n\nInvalid challenge ID: `" + idStr + "`"
		}
		return renderChallenge(id)
	case strings.HasPrefix(path, "badge/"):
		return renderBadge(strings.TrimPrefix(path, "badge/"))
	default:
		return "# Crucible Arena\n\nUnknown route `" + path + "`. [Back to Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible)"
	}
}

func renderHome() string {
	nRealms, nReports, nChallenges, openChallenges := Counts()
	var b strings.Builder

	b.WriteString("# Crucible Arena — Proof-of-Fuzzing & Invariant Bounties\n\n")
	b.WriteString("Deterministic property-based fuzzing attestations and escrowed `ugnot` invariant challenges for Gno.land realms.\n\n")
	b.WriteString("[Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible) | [Leaderboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible:leaderboard)\n\n")

	b.WriteString("## Live Metrics\n\n")
	b.WriteString("| Realms Attested | Fuzz Reports | Total Challenges | Open Bounties | Escrowed Bounty (ugnot) |\n")
	b.WriteString("|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(nRealms) +
		" | " + strconv.Itoa(nReports) +
		" | " + strconv.Itoa(nChallenges) +
		" | " + strconv.Itoa(openChallenges) +
		" | " + strconv.FormatInt(escrowLockedUgnot, 10) + " |\n\n")

	b.WriteString("## Registered Realms\n\n")
	if len(realms) == 0 {
		b.WriteString("_No realms registered yet. Run `crucible fuzz` and submit a Proof-of-Fuzzing attestation._\n\n")
	} else {
		b.WriteString("| Realm | Status | Trust Score | Fuzz Runs | Invariants | Passport |\n")
		b.WriteString("|---|---|---:|---:|---:|---|\n")
		for _, rec := range realms {
			b.WriteString("| `" + rec.PkgPath + "` | **" + rec.Status + "** | " +
				strconv.Itoa(rec.TrustScore) + "/100 | " +
				strconv.Itoa(rec.TotalRuns) + " | " +
				strconv.Itoa(rec.InvariantsCount) + " | " +
				"[View](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible:realm/" + rec.PkgPath + ") |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Invariant Bounty Arena\n\n")
	if len(challenges) == 0 {
		b.WriteString("_No invariant challenges open yet. Call `CreateChallenge` with attached `ugnot` to stake a bounty on your realm's invariants._\n")
	} else {
		b.WriteString("| # | Target Realm | Invariant | Reward (ugnot) | Status | Detail |\n")
		b.WriteString("|---:|---|---|---:|---|---|\n")
		for _, ch := range challenges {
			b.WriteString("| #" + strconv.FormatInt(ch.ID, 10) +
				" | `" + ch.TargetPkgPath + "` | " + sanitizeCell(ch.InvariantDesc) +
				" | " + strconv.FormatInt(ch.RewardUgnot, 10) +
				" | **" + ch.Status + "** | " +
				"[Inspect](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible:challenge/" + strconv.FormatInt(ch.ID, 10) + ") |\n")
		}
	}

	return b.String()
}

func renderRealm(pkgPath string) string {
	rec, ok := GetRealmSummary(pkgPath)
	if !ok {
		return "# Realm Not Found\n\n`" + pkgPath + "` has no Crucible attestations yet.\n\n[Back to Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible)"
	}
	var b strings.Builder
	b.WriteString("# Verification Passport: `" + rec.PkgPath + "`\n\n")
	b.WriteString("[Back to Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible) | [Verification Badge](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible:badge/" + rec.PkgPath + ")\n\n")
	b.WriteString("- **Status**: `" + rec.Status + "`\n")
	b.WriteString("- **Trust Score**: `" + strconv.Itoa(rec.TrustScore) + "/100`\n")
	b.WriteString("- **Owner**: `" + string(rec.Owner) + "`\n")
	b.WriteString("- **Source SHA-256**: `" + rec.SourceHash + "`\n")
	if rec.RepoURL != "" {
		b.WriteString("- **Repository**: " + rec.RepoURL + "\n")
	}
	b.WriteString("- **Total Fuzz Runs**: `" + strconv.Itoa(rec.TotalRuns) + "`\n")
	b.WriteString("- **Properties / Invariants**: `" + strconv.Itoa(rec.PropertiesCount) + " / " + strconv.Itoa(rec.InvariantsCount) + "`\n")
	b.WriteString("- **Last Seed**: `" + strconv.FormatUint(rec.LastSeed, 10) + "`\n")
	b.WriteString("- **Last Digest**: `" + rec.LastReportHash + "`\n")
	if rec.LastShrunkTrace != "" {
		b.WriteString("- **Counterexample Trace**: `" + rec.LastShrunkTrace + "`\n")
	}
	b.WriteString("\n### Reproduce Locally\n\n```bash\n")
	b.WriteString("crucible fetch " + rec.PkgPath + " --rpc onyx\n")
	b.WriteString("crucible fuzz " + rec.PkgPath + " --seed " + strconv.FormatUint(rec.LastSeed, 10) + "\n")
	b.WriteString("```\n")
	return b.String()
}

func renderChallenge(id int64) string {
	ch, ok := GetChallenge(id)
	if !ok {
		return "# Challenge Not Found\n\nNo challenge with ID `" + strconv.FormatInt(id, 10) + "`.\n\n[Back](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible)"
	}
	var b strings.Builder
	b.WriteString("# Invariant Challenge #" + strconv.FormatInt(ch.ID, 10) + "\n\n")
	b.WriteString("[Back to Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible)\n\n")
	b.WriteString("- **Target Realm**: `" + ch.TargetPkgPath + "`\n")
	b.WriteString("- **Invariant**: " + ch.InvariantDesc + "\n")
	b.WriteString("- **Escrowed Reward**: `" + strconv.FormatInt(ch.RewardUgnot, 10) + " ugnot`\n")
	b.WriteString("- **Status**: `" + ch.Status + "`\n")
	b.WriteString("- **Creator**: `" + string(ch.Creator) + "`\n")
	if ch.SeedHint != "" {
		b.WriteString("- **Seed Hint**: `" + ch.SeedHint + "`\n")
	}
	if ch.Winner != "" {
		b.WriteString("- **Winner**: `" + string(ch.Winner) + "` (Submission #" + strconv.FormatInt(ch.WinningSubID, 10) + ")\n")
	}

	b.WriteString("\n## Submitted Counterexamples\n\n")
	found := false
	for _, s := range submissions {
		if s.ChallengeID != id {
			continue
		}
		if !found {
			b.WriteString("| Sub # | Breaker | Seed | Shrunk Trace | Verdict |\n")
			b.WriteString("|---:|---|---:|---|---|\n")
			found = true
		}
		b.WriteString("| #" + strconv.FormatInt(s.ID, 10) +
			" | `" + string(s.Breaker) + "` | " +
			strconv.FormatUint(s.Seed, 10) +
			" | `" + sanitizeCell(s.ShrunkTrace) + "` | **" + s.Verdict + "** |\n")
	}
	if !found {
		b.WriteString("_No counterexamples submitted yet._\n")
	}
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Crucible Leaderboard\n\n")
	b.WriteString("[Back to Dashboard](/r/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible)\n\n")
	if len(breakers) == 0 {
		b.WriteString("_No hunters or auditors recorded yet._\n")
		return b.String()
	}
	b.WriteString("| Address | Breaks Won | Reports Submitted | Total Earned (ugnot) |\n")
	b.WriteString("|---|---:|---:|---:|\n")
	for _, st := range breakers {
		b.WriteString("| `" + string(st.Address) + "` | " +
			strconv.Itoa(st.BreaksWon) + " | " +
			strconv.Itoa(st.ReportsSent) + " | " +
			strconv.FormatInt(st.EarnedUgnot, 10) + " |\n")
	}
	return b.String()
}

func renderBadge(pkgPath string) string {
	rec, ok := GetRealmSummary(pkgPath)
	status := StatusUnverified
	score := 0
	color := "#64748b"
	if ok {
		status = rec.Status
		score = rec.TrustScore
		if status == StatusVerified {
			color = "#10b981"
		} else if status == StatusBroken {
			color = "#ef4444"
		}
	}
	label := status + " " + strconv.Itoa(score) + "/100"
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="260" height="28">` +
		`<rect width="100" height="28" rx="4" fill="#0f172a"/>` +
		`<rect x="96" width="164" height="28" rx="4" fill="` + color + `"/>` +
		`<text x="12" y="18" fill="#f8fafc" font-family="monospace" font-size="12">CRUCIBLE</text>` +
		`<text x="108" y="18" fill="#ffffff" font-family="monospace" font-size="12">` + label + `</text>` +
		`</svg>`
	return "# Badge: `" + pkgPath + "`\n\nStatus: **" + label + "**\n\n```svg\n" + svg + "\n```\n"
}

func sanitizeCell(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "\\|")
	return s
}
