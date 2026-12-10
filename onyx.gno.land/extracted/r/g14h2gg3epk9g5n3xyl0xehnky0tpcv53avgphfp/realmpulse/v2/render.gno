package realmpulse

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	rp "gno.land/p/g14h2gg3epk9g5n3xyl0xehnky0tpcv53avgphfp/realmpulse/v2"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("rules", renderRules)
	router.HandleFunc("audit/{id}", renderAuditDetail)
	router.SetNotFoundHandler(renderNotFound)
}

// Render serves the interactive gnoweb markdown & SVG UI for RealmPulse v1.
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

	b.WriteString(rp.RenderHeroMarkdown(auditsByID.Size(), activeAttestCount, canonicalByTarget.Size()))
	b.WriteString("\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Content-Addressed Gate\n\n")
	b.WriteString("Every audit is keyed by immutable **SHA-256** (`IsHashPassing(sha256, 85)`). Unverified submissions can never spoof `IsCanonicalAuditPassing`.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### 12 Interrealm-v2 Rules\n\n")
	b.WriteString("Function-scoped, rune-safe GnoVM static analyzer catches Class 1a–4 bugs, `OriginSend` guards, pointer leaks, and coin locks with line numbers.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Real Active Conviction\n\n")
	b.WriteString("Independent EOA reviewers stake `ugnot` to promote canonical audits (`>= 0.2 GNOT`, `Verify > 2x Dispute`). Withdrawing stake immediately unbonds weight.\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\":rules\" label=\"Inspect 12 Interrealm-v2 Rules\" variant=\"outline\" />\n\n")

	b.WriteString("## Latest On-Chain Audits (Newest 25)\n\n")
	if auditsByID.Size() == 0 {
		b.WriteString("> [!NOTE]\n> No audits submitted yet. Submit a realm audit below or via `gnomcp` / `gnokey`.\n\n")
	} else {
		b.WriteString("| ID | Target Realm | Status | Grade | Score | C/H/M/L | Active Stake (ugnot) | SHA-256 |\n")
		b.WriteString("|---|---|---|---|---|---|---|---|\n")
		shown := 0
		auditsByID.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 25 {
				return true
			}
			rec, ok := val.(*AuditRecord)
			if !ok {
				return false
			}
			idStr := strconv.FormatUint(rec.ID, 10)
			hashShort := rec.Report.SourceSHA256
			if len(hashShort) > 10 {
				hashShort = hashShort[:10]
			}
			statusLbl := "UNVERIFIED"
			if rec.Canonical {
				statusLbl = "**CANONICAL**"
			}
			findingsStr := strconv.Itoa(rec.Report.CriticalCount) + "/" +
				strconv.Itoa(rec.Report.HighCount) + "/" +
				strconv.Itoa(rec.Report.MediumCount) + "/" +
				strconv.Itoa(rec.Report.LowCount)
			b.WriteString("| [#" + idStr + "](:audit/" + idStr + ") | " + safeCodeCell(rec.TargetPath) + " | " +
				statusLbl + " | **" + rec.Report.Grade + "** | " + strconv.Itoa(rec.Report.Score) + "/100 | " +
				findingsStr + " | +" + strconv.FormatInt(rec.ActiveVerifyStakeUg, 10) + " / -" +
				strconv.FormatInt(rec.ActiveDisputeStakeUg, 10) + " | `" + hashShort + "` |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Submit an On-Chain Audit\n\n")
	b.WriteString("<gno-form exec=\"SubmitAudit\">\n")
	b.WriteString("<gno-input name=\"targetPath\" placeholder=\"Target path (e.g. gno.land/r/sys/namereg/v0)\" required=\"true\" />\n")
	b.WriteString("<gno-textarea name=\"sourceCode\" placeholder=\"Paste Gno realm source code to audit on-chain (16..65536 bytes)\" rows=\"8\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"summary\" placeholder=\"Short audit note (optional, max 280 chars)\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## Reviewer Stake Recovery\n\n")
	b.WriteString("Withdraw all active conviction `ugnot` staked by your EOA (automatically unbonds your attestations and recomputes canonical consensus):\n\n")
	b.WriteString("<gno-button href=\"/r/g14h2gg3epk9g5n3xyl0xehnky0tpcv53avgphfp/realmpulse/v2$help&func=WithdrawStake\" label=\"Withdraw Staked ugnot (MsgCall)\" variant=\"outline\" />\n")

	res.Write(b.String())
}

func renderAuditDetail(res *mux.ResponseWriter, req *mux.Request) {
	idParam := req.GetVar("id")
	id, err := strconv.ParseUint(idParam, 10, 64)
	if err != nil {
		res.Write("> [!WARNING]\n> Invalid audit ID: `" + safeInline(idParam) + "`\n\n[Back to Registry](:)")
		return
	}
	rec, ok := getAudit(id)
	if !ok {
		res.Write("> [!WARNING]\n> Audit #" + strconv.FormatUint(id, 10) + " not found.\n\n[Back to Registry](:)")
		return
	}
	idStr := strconv.FormatUint(rec.ID, 10)

	var b strings.Builder
	b.WriteString("[← Back to RealmPulse Registry](:)\n\n")
	b.WriteString(rp.RenderShieldMarkdown(rec.TargetPath, rec.Report, rec.Canonical))
	b.WriteString("\n\n")

	consensusStr := "UNVERIFIED (needs >= 200000ugnot independent VERIFY stake & >2x DISPUTE stake)"
	if rec.Canonical {
		consensusStr = "CANONICAL VERIFIED"
	}

	b.WriteString("## Audit Certificate #" + idStr + "\n\n")
	b.WriteString("- **Target:** " + sanitize.InlineCode(rec.TargetPath) + "\n")
	b.WriteString("- **Consensus Status:** **" + consensusStr + "**\n")
	b.WriteString("- **Auditor:** `" + rec.Auditor.String() + "`\n")
	b.WriteString("- **Block Height:** " + strconv.FormatInt(rec.BlockHeight, 10) + "\n")
	b.WriteString("- **Source SHA-256:** `" + rec.Report.SourceSHA256 + "`\n")
	b.WriteString("- **Source Size:** " + strconv.Itoa(rec.Report.SourceBytes) + " bytes (" + strconv.Itoa(rec.Report.LineCount) + " lines)\n")
	b.WriteString("- **Active Conviction Stake:** `" + strconv.FormatInt(rec.ActiveVerifyStakeUg, 10) + " ugnot` VERIFY (" +
		strconv.Itoa(rec.VerifyCount) + ") / `" + strconv.FormatInt(rec.ActiveDisputeStakeUg, 10) + " ugnot` DISPUTE (" +
		strconv.Itoa(rec.DisputeCount) + ")\n")
	if rec.Summary != "" {
		b.WriteString("- **Summary:** " + safeInline(rec.Summary) + "\n")
	}
	b.WriteString("\n")

	b.WriteString("### Line-Anchored Static Analysis Findings\n\n")
	if len(rec.Report.Findings) == 0 {
		b.WriteString("> [!SUCCESS]\n> **0 issues detected** across all 12 deterministic Interrealm-v2 & gnoweb rules.\n\n")
	} else {
		b.WriteString("| Rule | Severity | Location | Penalty | Finding | Remediation |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, f := range rec.Report.Findings {
			loc := safeCodeCell(f.FuncName + ":" + strconv.Itoa(f.Line))
			b.WriteString("| `" + f.RuleID + "` | **" + f.Severity + "** | " + loc + " | -" + strconv.Itoa(f.Penalty) +
				" | " + safeCell(f.Title) + " | " + safeCell(f.Remediation) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("### Independent Community Attestations (Latest 25)\n\n")
	rawTree := attestationsByAudit.Get(auditKey(id))
	if rawTree == nil {
		b.WriteString("_No independent staked attestations recorded yet._\n\n")
	} else if tree, treeOK := rawTree.(*avl.Tree); !treeOK || tree.Size() == 0 {
		b.WriteString("_No independent staked attestations recorded yet._\n\n")
	} else {
		b.WriteString("| Reviewer | Verdict | State | Stake (ugnot) | Block | Note |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		shown := 0
		tree.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 25 {
				return true
			}
			a, aOK := val.(*Attestation)
			if !aOK {
				return false
			}
			state := "ACTIVE"
			if !a.Active {
				state = "WITHDRAWN"
			}
			b.WriteString("| `" + a.Reviewer.String() + "` | **" + a.Verdict + "** | " + state + " | " +
				strconv.FormatInt(a.StakeUgnot, 10) + " | " + strconv.FormatInt(a.BlockHeight, 10) +
				" | " + safeCell(a.Note) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("### Stake & Attest This Audit (Min 100000ugnot, Non-Auditor EOA)\n\n")
	b.WriteString("<gno-form exec=\"AttestAudit\">\n")
	b.WriteString("<gno-input name=\"auditID\" placeholder=\"Audit ID\" value=\"" + idStr + "\" readonly=\"true\" required=\"true\" />\n")
	b.WriteString("<gno-select name=\"verdict\" value=\"VERIFY\" description=\"Confirm source matches target & audit is accurate\" />\n")
	b.WriteString("<gno-select name=\"verdict\" value=\"DISPUTE\" description=\"Challenge spoofed source or inaccurate audit\" />\n")
	b.WriteString("<gno-input name=\"note\" placeholder=\"Verification or dispute evidence (max 280 chars)\" />\n")
	b.WriteString("</gno-form>\n")

	res.Write(b.String())
}

func renderRules(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("[← Back to RealmPulse Registry](:)\n\n")
	b.WriteString("# RealmPulse v1 Interrealm-v2 Rule Catalog (12 Rules)\n\n")
	b.WriteString("Every submitted Gno source payload is lexed with rune-literal & comment awareness and analyzed per-function deterministically on-chain:\n\n")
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
