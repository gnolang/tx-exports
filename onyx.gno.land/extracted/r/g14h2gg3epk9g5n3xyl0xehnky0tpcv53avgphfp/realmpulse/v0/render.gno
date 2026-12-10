package realmpulse

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	rp "gno.land/p/g14h2gg3epk9g5n3xyl0xehnky0tpcv53avgphfp/realmpulse/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("rules", renderRules)
	router.HandleFunc("audit/{id}", renderAuditDetail)
	router.SetNotFoundHandler(renderNotFound)
}

// Render serves the interactive gnoweb markdown & SVG UI for RealmPulse.
func Render(path string) string {
	return router.Render(path)
}

func safeInline(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", "\\$")
}

func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", "\\$")
}

func safeCodeCell(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(sanitize.InlineCode(s), "|", "\\|"), "$", "\\$")
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder

	b.WriteString(rp.RenderHeroMarkdown(auditsByID.Size(), totalAttestations, passingLatestCount))
	b.WriteString("\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### On-Chain Static Auditor\n\n")
	b.WriteString("Every audit executes **10 deterministic Interrealm-v2 & gnoweb rules** directly inside the GnoVM, sealing a permanent SHA-256 fingerprint and SVG Shield.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Composable Security Gate\n\n")
	b.WriteString("Other realms can gate cross-calls via `IsAuditPassing(target, 85)` and `GetLatestScore(target)` with deterministic `avl.Tree` reads.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Community Conviction\n\n")
	b.WriteString("Reviewers counter-sign or dispute audits with optional withdrawable `ugnot` conviction stakes guarded by `cur.Previous().IsUserCall()`.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\":rules\" label=\"Inspect 10 Interrealm-v2 Rules\" variant=\"outline\" />\n\n")

	b.WriteString("## Latest On-Chain Audits\n\n")
	if auditsByID.Size() == 0 {
		b.WriteString("> [!NOTE]\n> No audits submitted yet. Submit the first realm audit using the form below or via `gnomcp` / `gnokey`.\n\n")
	} else {
		b.WriteString("| ID | Target Realm | Grade | Score | Findings (C/H/M/L) | Verifies | SHA-256 |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		shown := 0
		auditsByID.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 25 {
				return true
			}
			rec := val.(*AuditRecord)
			idStr := strconv.FormatUint(rec.ID, 10)
			hashShort := rec.Report.SourceSHA256
			if len(hashShort) > 10 {
				hashShort = hashShort[:10]
			}
			findingsStr := strconv.Itoa(rec.Report.CriticalCount) + "/" +
				strconv.Itoa(rec.Report.HighCount) + "/" +
				strconv.Itoa(rec.Report.MediumCount) + "/" +
				strconv.Itoa(rec.Report.LowCount)
			b.WriteString("| [#" + idStr + "](:audit/" + idStr + ") | " + safeCodeCell(rec.TargetPath) + " | **" +
				rec.Report.Grade + "** | " + strconv.Itoa(rec.Report.Score) + "/100 | " + findingsStr + " | " +
				strconv.Itoa(rec.VerifyCount) + "✓ / " + strconv.Itoa(rec.DisputeCount) + "✗ | `" + hashShort + "` |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Submit an On-Chain Audit\n\n")
	b.WriteString("<gno-form exec=\"SubmitAudit\">\n")
	b.WriteString("<gno-input name=\"targetPath\" placeholder=\"Target package path (e.g. gno.land/r/sys/namereg/v0)\" required=\"true\" />\n")
	b.WriteString("<gno-textarea name=\"sourceCode\" placeholder=\"Paste Gno realm source code to audit on-chain\" rows=\"8\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"summary\" placeholder=\"Short audit note (optional, max 280 chars)\" />\n")
	b.WriteString("</gno-form>\n")

	res.Write(b.String())
}

func renderAuditDetail(res *mux.ResponseWriter, req *mux.Request) {
	idParam := req.GetVar("id")
	id, err := strconv.ParseUint(idParam, 10, 64)
	if err != nil {
		res.Write("> [!WARNING]\n> Invalid audit ID: `" + safeInline(idParam) + "`\n\n[Back to Registry](:)")
		return
	}
	raw := auditsByID.Get(auditKey(id))
	if raw == nil {
		res.Write("> [!WARNING]\n> Audit #" + strconv.FormatUint(id, 10) + " not found.\n\n[Back to Registry](:)")
		return
	}
	rec := raw.(*AuditRecord)
	idStr := strconv.FormatUint(rec.ID, 10)

	var b strings.Builder
	b.WriteString("[← Back to RealmPulse Registry](:)\n\n")
	b.WriteString(rp.RenderShieldMarkdown(rec.TargetPath, rec.Report))
	b.WriteString("\n\n")

	b.WriteString("## Audit Certificate #" + idStr + "\n\n")
	b.WriteString("- **Target:** " + sanitize.InlineCode(rec.TargetPath) + "\n")
	b.WriteString("- **Auditor:** `" + rec.Auditor.String() + "`\n")
	b.WriteString("- **Block Height:** " + strconv.FormatInt(rec.BlockHeight, 10) + "\n")
	b.WriteString("- **Source SHA-256:** `" + rec.Report.SourceSHA256 + "`\n")
	b.WriteString("- **Source Size:** " + strconv.Itoa(rec.Report.SourceBytes) + " bytes (" + strconv.Itoa(rec.Report.LineCount) + " lines)\n")
	b.WriteString("- **Community Consensus:** " + strconv.Itoa(rec.VerifyCount) + " Verified / " + strconv.Itoa(rec.DisputeCount) + " Disputed (" + strconv.FormatInt(rec.TotalStakedUg, 10) + " ugnot staked)\n")
	if rec.Summary != "" {
		b.WriteString("- **Summary:** " + safeInline(rec.Summary) + "\n")
	}
	b.WriteString("\n")

	b.WriteString("### Static Analysis Findings\n\n")
	if len(rec.Report.Findings) == 0 {
		b.WriteString("> [!SUCCESS]\n> **0 issues detected** across all 10 deterministic Interrealm-v2 & gnoweb rules.\n\n")
	} else {
		b.WriteString("| Rule | Severity | Penalty | Finding | Remediation |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for _, f := range rec.Report.Findings {
			b.WriteString("| `" + f.RuleID + "` | **" + f.Severity + "** | -" + strconv.Itoa(f.Penalty) +
				" | " + safeCell(f.Title) + " | " + safeCell(f.Remediation) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("### Community Attestations\n\n")
	if rawList := attestationsByAudit.Get(auditKey(id)); rawList == nil {
		b.WriteString("_No community attestations recorded yet._\n\n")
	} else {
		list := rawList.([]*Attestation)
		b.WriteString("| Reviewer | Verdict | Stake (ugnot) | Block | Note |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for _, a := range list {
			b.WriteString("| `" + a.Reviewer.String() + "` | **" + a.Verdict + "** | " +
				strconv.FormatInt(a.StakeUgnot, 10) + " | " + strconv.FormatInt(a.BlockHeight, 10) +
				" | " + safeCell(a.Note) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("### Attest or Dispute This Audit\n\n")
	b.WriteString("<gno-form exec=\"AttestAudit\">\n")
	b.WriteString("<gno-input name=\"auditID\" placeholder=\"Audit ID\" value=\"" + idStr + "\" readonly=\"true\" required=\"true\" />\n")
	b.WriteString("<gno-select name=\"verdict\" value=\"VERIFY\" />\n")
	b.WriteString("<gno-select name=\"verdict\" value=\"DISPUTE\" />\n")
	b.WriteString("<gno-input name=\"note\" placeholder=\"Verification or dispute note (max 280 chars)\" />\n")
	b.WriteString("</gno-form>\n")

	res.Write(b.String())
}

func renderRules(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("[← Back to RealmPulse Registry](:)\n\n")
	b.WriteString("# RealmPulse Interrealm-v2 Rule Catalog\n\n")
	b.WriteString("Every submitted Gno source payload is strip-lexed (comments & docstrings excluded) and evaluated deterministically on-chain against these **10 official Gno security & Onyx compatibility rules**:\n\n")
	b.WriteString("| Rule | Severity | Penalty | Title | Taxonomy | Remediation |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for _, spec := range rp.Catalog() {
		b.WriteString("| `" + spec.RuleID + "` | **" + spec.Severity + "** | -" + strconv.Itoa(spec.Penalty) +
			" | " + safeCell(spec.Title) + " | " + safeCell(spec.Taxonomy) + " | " + safeCell(spec.Remediation) + " |\n")
	}
	res.Write(b.String())
}

func renderNotFound(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("> [!WARNING]\n> Route not found: `" + safeInline(req.RawPath) + "`\n\n[Return to RealmPulse Registry](:)")
}
