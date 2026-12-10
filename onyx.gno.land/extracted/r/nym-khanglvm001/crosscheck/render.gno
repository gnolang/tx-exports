package crosscheck

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-khanglvm001/auditcheck/v0"
)

const (
	defaultPageSize = 20
	maxPageSize     = 50
)

// Render serves interactive gnoweb pages and machine-readable JSON snapshots:
//
//	""                       leaderboard and recent attestations (paginated)
//	"realm/<pkgPath>"        full audit history and badge grade for one realm
//	"auditor/<g1addr>"       auditor profile and published attestations
//	"report/<id>"            single attestation detail, endorsements, and actions
//	"guide"                  CLI and gnokey commands
//	"json"                   bounded JSON snapshot for the web inspector
//	"json/realm/<pkgPath>"   JSON snapshot for one realm's latest attestation
func Render(path string) string {
	rawPath := strings.TrimPrefix(path, "/")
	route := rawPath
	query := ""
	if i := strings.Index(rawPath, "?"); i >= 0 {
		route = rawPath[:i]
		query = rawPath[i+1:]
	}
	win := auditcheck.ParsePageQuery(query, defaultPageSize, maxPageSize)

	switch {
	case route == "":
		return renderHome(win)
	case route == "guide":
		return renderGuide()
	case strings.HasPrefix(route, "realm/"):
		return renderRealm(strings.TrimPrefix(route, "realm/"), win)
	case strings.HasPrefix(route, "auditor/"):
		return renderAuditor(address(strings.TrimPrefix(route, "auditor/")), win)
	case strings.HasPrefix(route, "report/"):
		id, err := strconv.Atoi(strings.TrimPrefix(route, "report/"))
		if r, ok := getReport(id); err == nil && ok {
			return renderReport(r)
		}
		return "# Attestation not found\n\n[Back to registry](" + base() + ")\n"
	case route == "json":
		return jsonSummary(win)
	case strings.HasPrefix(route, "json/realm/"):
		return jsonRealm(strings.TrimPrefix(route, "json/realm/"))
	default:
		return "# Page not found\n\n[Back to registry](" + base() + ")\n"
	}
}

func base() string {
	return strings.TrimPrefix(selfPath, runtime.ChainDomain())
}

func link(sub string) string {
	return base() + ":" + sub
}

func tx(fn string, args ...string) string {
	return txlink.Realm(selfPath).Call(fn, args...)
}

func renderHome(win auditcheck.PageWindow) string {
	var b strings.Builder
	b.WriteString("# CrossCheck Audit Attestation Registry\n\n")
	b.WriteString("Deterministic static security audit attestations for Gno.land realms and pure packages.\n\n")

	total, active, revoked, realms, endorsements := Stats()
	b.WriteString("| Attestations | Active | Revoked | Audited Realms | Peer Endorsements |\n")
	b.WriteString("|---:|---:|---:|---:|---:|\n")
	b.WriteString(ufmt.Sprintf("| %d | %d | %d | %d | %d |\n\n", total, active, revoked, realms, endorsements))

	b.WriteString(`<gno-button href="` + link("guide") + `" label="Publish an attestation" />` + "\n\n")

	b.WriteString("## Audited realms leaderboard\n\n")
	if latestByRealm.Size() == 0 {
		b.WriteString("No active attestations yet. Run `crosscheck attest-cmd` to publish the first report.\n\n")
	} else {
		b.WriteString("| Package | Grade | Findings (C/H/M/L) | Onyx Storage | Endorsements | Auditor |\n")
		b.WriteString("|---|---|---|---:|---:|---|\n")
		rows := 0
		latestByRealm.IterateByOffset(win.Offset, win.Limit, func(_ string, raw any) bool {
			r := raw.(*auditcheck.Report)
			b.WriteString(realmLeaderRow(r))
			rows++
			return rows >= win.Limit
		})
		b.WriteByte('\n')
	}

	b.WriteString("## Recent attestations\n\n")
	if reports.Size() == 0 {
		b.WriteString("No attestations recorded.\n")
	} else {
		b.WriteString("| ID | Package | Grade | Status | Digest | Auditor |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		skipped := 0
		rows := 0
		reports.ReverseIterate("", "", func(_ string, raw any) bool {
			if skipped < win.Offset {
				skipped++
				return false
			}
			r := raw.(*auditcheck.Report)
			b.WriteString(recentRow(r))
			rows++
			return rows >= win.Limit
		})
		if reports.Size() > win.Offset+rows {
			nextPage := strconv.Itoa(win.Page + 1)
			b.WriteString("\n[Next page](" + link("?page="+nextPage) + ")\n")
		}
	}

	b.WriteString("\nRoutes: `" + link("realm/<pkgPath>") + "`, `" + link("auditor/<g1addr>") + "`, `" + link("report/<id>") + "`, `" + link("json") + "`\n")
	return b.String()
}

func realmLeaderRow(r *auditcheck.Report) string {
	pkgCell := "[" + auditcheck.SafeCell(r.PkgPath) + "](" + link("realm/"+r.PkgPath) + ")"
	counts := ufmt.Sprintf("%d/%d/%d/%d", r.Counts.Critical, r.Counts.High, r.Counts.Medium, r.Counts.Low)
	audLink := "[" + auditcheck.ShortAddr(r.Auditor) + "](" + link("auditor/"+r.Auditor.String()) + ")"
	return "| " + pkgCell + " | " + auditcheck.GradeBadge(r.Grade()) + " | `" + counts + "` | " +
		auditcheck.FormatGNOT(r.DeployDepositUgnot()) + " | " + strconv.Itoa(len(r.Endorsers)) + " | " + audLink + " |\n"
}

func recentRow(r *auditcheck.Report) string {
	idStr := strconv.Itoa(r.ID)
	idCell := "[#" + idStr + "](" + link("report/"+idStr) + ")"
	pkgCell := "[" + auditcheck.SafeCell(r.PkgPath) + "](" + link("realm/"+r.PkgPath) + ")"
	audLink := "[" + auditcheck.ShortAddr(r.Auditor) + "](" + link("auditor/"+r.Auditor.String()) + ")"
	return "| " + idCell + " | " + pkgCell + " | **" + r.Grade() + "** | " + r.Status() +
		" | `" + auditcheck.ShortHash(r.ReportHash) + "` | " + audLink + " |\n"
}

func renderRealm(pkgPath string, win auditcheck.PageWindow) string {
	var b strings.Builder
	b.WriteString("[All attestations](" + base() + ") / Realm\n\n")
	if !auditcheck.IsValidPkgPath(pkgPath) {
		b.WriteString("# Invalid package path\n\nUse `" + link("realm/gno.land/r/<namespace>/<realm>") + "`.\n")
		return b.String()
	}

	b.WriteString("# " + auditcheck.SafeText(pkgPath) + "\n\n")
	if latest := GetLatestReport(pkgPath); latest != nil {
		b.WriteString("Current status: " + auditcheck.GradeBadge(latest.Grade()) + " (report [#" +
			strconv.Itoa(latest.ID) + "](" + link("report/"+strconv.Itoa(latest.ID)) + "), " +
			strconv.Itoa(len(latest.Endorsers)) + " peer endorsements)\n\n")
		b.WriteString("Summary: " + auditcheck.SafeText(latest.Summary) + "\n\n")
	} else {
		b.WriteString("No active attestation on record for this package.\n\n")
	}

	b.WriteString("## Audit history\n\n")
	prefix := pkgPath + "|"
	skipped := 0
	rows := 0
	var tb strings.Builder
	tb.WriteString("| ID | Grade | C/H/M/L | Status | Tool | Report Digest | Auditor |\n")
	tb.WriteString("|---|---|---|---|---|---|---|\n")
	byRealm.ReverseIterate(prefix, prefix+"\xff", func(_ string, raw any) bool {
		if skipped < win.Offset {
			skipped++
			return false
		}
		r := raw.(*auditcheck.Report)
		idStr := strconv.Itoa(r.ID)
		counts := ufmt.Sprintf("%d/%d/%d/%d", r.Counts.Critical, r.Counts.High, r.Counts.Medium, r.Counts.Low)
		audLink := "[" + auditcheck.ShortAddr(r.Auditor) + "](" + link("auditor/"+r.Auditor.String()) + ")"
		tb.WriteString("| [#" + idStr + "](" + link("report/"+idStr) + ") | **" + r.Grade() + "** | `" +
			counts + "` | " + r.Status() + " | " + auditcheck.SafeCell(r.ToolVersion) + " | `" +
			auditcheck.ShortHash(r.ReportHash) + "` | " + audLink + " |\n")
		rows++
		return rows >= win.Limit
	})
	if rows == 0 {
		b.WriteString("No attestations submitted for this package yet.\n")
	} else {
		b.WriteString(tb.String())
	}
	return b.String()
}

func renderAuditor(a address, win auditcheck.PageWindow) string {
	var b strings.Builder
	b.WriteString("[All attestations](" + base() + ") / Auditor\n\n")
	if !a.IsValid() {
		b.WriteString("# Invalid auditor address\n\nPass a valid `g1...` address.\n")
		return b.String()
	}

	b.WriteString("# Auditor " + auditcheck.ShortAddr(a) + "\n\n")
	b.WriteString("Address: `" + a.String() + "`\n\n")

	prefix := a.String() + "|"
	skipped := 0
	rows := 0
	var tb strings.Builder
	tb.WriteString("| ID | Package | Grade | Status | Endorsements | Digest |\n")
	tb.WriteString("|---|---|---|---|---:|---|\n")
	byAuditor.ReverseIterate(prefix, prefix+"\xff", func(_ string, raw any) bool {
		if skipped < win.Offset {
			skipped++
			return false
		}
		r := raw.(*auditcheck.Report)
		idStr := strconv.Itoa(r.ID)
		tb.WriteString("| [#" + idStr + "](" + link("report/"+idStr) + ") | [" + auditcheck.SafeCell(r.PkgPath) +
			"](" + link("realm/"+r.PkgPath) + ") | **" + r.Grade() + "** | " + r.Status() + " | " +
			strconv.Itoa(len(r.Endorsers)) + " | `" + auditcheck.ShortHash(r.ReportHash) + "` |\n")
		rows++
		return rows >= win.Limit
	})
	if rows == 0 {
		b.WriteString("This auditor has not published any attestations yet.\n")
	} else {
		b.WriteString(tb.String())
	}
	return b.String()
}

func renderReport(r *auditcheck.Report) string {
	idStr := strconv.Itoa(r.ID)
	var b strings.Builder
	b.WriteString("[All attestations](" + base() + ") / [Realm](" + link("realm/"+r.PkgPath) + ") / Report #" + idStr + "\n\n")
	b.WriteString("# Attestation #" + idStr + " (" + auditcheck.SafeText(r.PkgPath) + ")\n\n")
	b.WriteString(auditcheck.GradeBadge(r.Grade()) + " | Status: **" + r.Status() + "** | CrossCheck v" + auditcheck.SafeText(r.ToolVersion) + "\n\n")

	if r.Summary != "" {
		b.WriteString("Summary: " + auditcheck.SafeText(r.Summary) + "\n\n")
	}
	if r.Revoked {
		b.WriteString("> [!WARNING] Revoked\n> " + auditcheck.SafeText(r.RevokeReason) + "\n\n")
	}

	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Package | `" + auditcheck.SafeCell(r.PkgPath) + "` |\n")
	b.WriteString("| Auditor | [" + auditcheck.ShortAddr(r.Auditor) + "](" + link("auditor/"+r.Auditor.String()) + ") |\n")
	b.WriteString("| Source SHA-256 | `" + r.SourceHash + "` |\n")
	b.WriteString("| Report SHA-256 | `" + r.ReportHash + "` |\n")
	b.WriteString(ufmt.Sprintf("| Findings | %d Critical, %d High, %d Medium, %d Low |\n",
		r.Counts.Critical, r.Counts.High, r.Counts.Medium, r.Counts.Low))
	b.WriteString("| Storage footprint | " + strconv.FormatInt(r.StorageBytes, 10) + " bytes (~" +
		auditcheck.FormatGNOT(r.DeployDepositUgnot()) + " at 100 ugnot/byte) |\n")
	b.WriteString("| Submitted | " + r.SubmittedAt.UTC().Format("2006-01-02 15:04 UTC") + " |\n\n")

	b.WriteString("## Peer endorsements (" + strconv.Itoa(len(r.Endorsers)) + ")\n\n")
	if len(r.Endorsers) == 0 {
		b.WriteString("No peer auditor endorsements yet.\n\n")
	} else {
		for _, e := range r.Endorsers {
			b.WriteString("- [" + auditcheck.ShortAddr(e) + "](" + link("auditor/"+e.String()) + ")\n")
		}
		b.WriteByte('\n')
	}

	if !r.Revoked {
		b.WriteString("## Actions\n\n")
		b.WriteString(`<gno-button href="` + tx("EndorseAttestation", "id", idStr) + `" label="Endorse attestation" variant="success" />` + "\n\n")
		b.WriteString("<gno-form exec=\"RevokeAttestation\">\n")
		b.WriteString("  <gno-input name=\"id\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n")
		b.WriteString("  <gno-input name=\"reason\" type=\"text\" placeholder=\"Reason for revocation (original auditor only)\" />\n")
		b.WriteString("</gno-form>\n")
	}
	return b.String()
}

func renderGuide() string {
	var b strings.Builder
	b.WriteString("[All attestations](" + base() + ") / Guide\n\n")
	b.WriteString("# Publish a CrossCheck attestation\n\n")
	b.WriteString("1. Run `crosscheck scan ./gno` locally to inspect all 8 AST security rules and the Onyx storage deposit estimate.\n")
	b.WriteString("2. Generate the exact `gnokey` call with `crosscheck attest-cmd ./gno --pkg-path gno.land/r/<namespace>/<realm>`.\n")
	b.WriteString("3. Broadcast the call to `" + selfPath + "`.\n\n")
	b.WriteString("```sh\n")
	b.WriteString("crosscheck scan ./gno --format text --fail-on high\n")
	b.WriteString("crosscheck attest-cmd ./gno --pkg-path gno.land/r/nym-khanglvm001/crosscheck\n")
	b.WriteString("```\n\n")
	b.WriteString("Query JSON state over ABCI:\n\n```sh\n")
	b.WriteString("gnokey query vm/qrender -data \"" + selfPath + ":json\" -remote https://rpc.onyx.testnets.gno.land:443\n")
	b.WriteString("```\n")
	return b.String()
}

func jsonSummary(win auditcheck.PageWindow) string {
	total, active, revoked, realms, endorsements := Stats()
	var b strings.Builder
	b.WriteString(`{"realm":` + jstr(selfPath))
	b.WriteString(`,"chain_id":` + jstr(runtime.ChainID()))
	b.WriteString(`,"height":` + strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(ufmt.Sprintf(`,"stats":{"total":%d,"active":%d,"revoked":%d,"realms":%d,"endorsements":%d}`,
		total, active, revoked, realms, endorsements))
	b.WriteString(`,"latest":[`)
	n := 0
	latestByRealm.IterateByOffset(win.Offset, win.Limit, func(_ string, raw any) bool {
		if n > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonReport(raw.(*auditcheck.Report)))
		n++
		return n >= win.Limit
	})
	b.WriteString(`]}`)
	return b.String()
}

func jsonRealm(pkgPath string) string {
	r := GetLatestReport(pkgPath)
	if r == nil {
		return `{"error":"attestation not found"}`
	}
	return jsonReport(r)
}

func jsonReport(r *auditcheck.Report) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.Itoa(r.ID))
	b.WriteString(`,"pkg_path":` + jstr(r.PkgPath))
	b.WriteString(`,"grade":` + jstr(r.Grade()))
	b.WriteString(`,"status":` + jstr(r.Status()))
	b.WriteString(`,"source_hash":` + jstr(r.SourceHash))
	b.WriteString(`,"report_hash":` + jstr(r.ReportHash))
	b.WriteString(`,"tool_version":` + jstr(r.ToolVersion))
	b.WriteString(ufmt.Sprintf(`,"counts":{"critical":%d,"high":%d,"medium":%d,"low":%d}`,
		r.Counts.Critical, r.Counts.High, r.Counts.Medium, r.Counts.Low))
	b.WriteString(`,"storage_bytes":` + strconv.FormatInt(r.StorageBytes, 10))
	b.WriteString(`,"deploy_deposit_ugnot":` + strconv.FormatInt(r.DeployDepositUgnot(), 10))
	b.WriteString(`,"auditor":` + jstr(r.Auditor.String()))
	b.WriteString(`,"endorsements":` + strconv.Itoa(len(r.Endorsers)))
	b.WriteString(`,"summary":` + jstr(r.Summary))
	b.WriteString(`,"submitted_at":` + strconv.FormatInt(r.SubmittedAt.Unix(), 10))
	b.WriteByte('}')
	return b.String()
}

func jstr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20 || c == '<' || c == '>' || c == '&':
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
