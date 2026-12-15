package board

import (
	"strconv"
	"strings"

	pager "gno.land/p/g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex/pager/v0"
)

// self is this realm's gnoweb path. The deploy script rewrites it.
const self = "/r/g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex/assayer3/board"

// repoURL is where people get the assayer CLI and dApp.
const repoURL = "https://github.com/longbds0108/Assayer"

// Render routes:
//
//	""                 latest audits as cards (paginated)
//	"pkg/<pkgpath>"    version history of one package, with gas deltas
//	"report/<id>"      one full report
//	"badge/<pkgpath>"  hallmarks and a snippet for a README
//	"api/..."          JSON for dApps (see json.gno)
func Render(path string) string {
	base := pager.Base(path)
	switch {
	case base == "":
		return renderHome(path)
	case strings.HasPrefix(base, "api/"):
		return renderAPI(strings.TrimPrefix(base, "api/"), path)
	case strings.HasPrefix(base, "pkg/"):
		return renderPkg(strings.TrimPrefix(base, "pkg/"), path)
	case strings.HasPrefix(base, "report/"):
		id, err := strconv.Atoi(strings.TrimPrefix(base, "report/"))
		if err != nil {
			return notFound("That report number is not valid.")
		}
		return renderReport(id)
	case strings.HasPrefix(base, "badge/"):
		return renderBadge(strings.TrimPrefix(base, "badge/"))
	}
	return notFound("This page does not exist.")
}

func notFound(why string) string {
	return "# Not found\n\n" + why + "\n\n[Back to the board](" + self + ")\n"
}

// shortName is the last element of a package path.
func shortName(pkgPath string) string {
	if i := strings.LastIndex(pkgPath, "/"); i >= 0 {
		return pkgPath[i+1:]
	}
	return pkgPath
}

// displayPath shortens an address namespace so a path fits a column:
// gno.land/r/g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex/app -> gno.land/r/g1yd9j…s9ex/app.
func displayPath(pkgPath string) string {
	parts := strings.Split(pkgPath, "/")
	if len(parts) > 2 && strings.HasPrefix(parts[2], "g1") && len(parts[2]) > 20 {
		parts[2] = parts[2][:5] + "…" + parts[2][len(parts[2])-4:]
	}
	return strings.Join(parts, "/")
}

func verdict(score int) (kind, text string) {
	switch {
	case score < 50:
		return "CAUTION", "Not safe to deploy"
	case score < 80:
		return "WARNING", "Fix before deploying"
	}
	return "SUCCESS", "Ready to deploy"
}

func countFindings(r *Report) string {
	counts := map[string]int{}
	for _, f := range r.Findings {
		counts[f.Severity]++
	}
	var parts []string
	for _, s := range []string{"critical", "high", "medium", "low", "info"} {
		if counts[s] > 0 {
			parts = append(parts, strconv.Itoa(counts[s])+" "+s)
		}
	}
	if len(parts) == 0 {
		return "no findings"
	}
	return strings.Join(parts, ", ")
}

func group(n int64) string {
	s := strconv.FormatInt(n, 10)
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteByte(s[i])
	}
	return b.String()
}

func prettyClass(c string) string { return strings.Replace(c, "^2", "²", 1) }

// ---- home ----

func renderHome(path string) string {
	var b strings.Builder
	b.WriteString("# Assayer board\n\n")
	b.WriteString("Gno realms audited before they were deployed. Each audit runs 21 checks for logic bugs and costly state, ")
	b.WriteString("measures how gas grows as the state fills up, and is stamped with five marks: overall, security, state, cost and quality.\n\n")
	b.WriteString("> [!NOTE]\n> Each report is published by the wallet that ran it; the board does not re-run audits. ")
	b.WriteString("The result stays sealed for a window (about a day) while other wallets attest it blind: each sends a hash of the result ")
	b.WriteString("and its own address. After the reveal the board counts the attestations that match. ")
	b.WriteString("This proves each counted wallet knew the result before it was public, not that the wallets are independent of each other.\n\n")

	b.WriteString("<gno-columns>\n<gno-frame>\n\n### " + strconv.Itoa(Count()) + " audits\n\npublished on this board\n\n</gno-frame>\n<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n\n### " + strconv.Itoa(PackageCount()) + " packages\n\nwith their version history\n\n</gno-frame>\n<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n\n### Audit yours\n\n<gno-button href=\"" + repoURL + "\" label=\"Get Assayer\" />\n\n</gno-frame>\n</gno-columns>\n\n")

	offset, limit := pager.Parse(path)
	if limit > 12 {
		limit = 12
	}
	page := pager.Of(reports, offset, limit, true)
	if len(page.Items) == 0 {
		b.WriteString("> [!NOTE]\n> No audits yet. Run `assayer audit` on a realm, then publish it from the report.\n")
		return b.String()
	}
	b.WriteString("## Latest audits\n\n<gno-columns>\n")
	for i, it := range page.Items {
		r, ok := it.Value.(*Report)
		if !ok {
			continue
		}
		if i > 0 {
			b.WriteString("<gno-columns-sep />\n")
		}
		link := self + ":report/" + strconv.Itoa(r.ID)
		b.WriteString("<gno-frame>\n\n")
		if r.Revealed {
			_, v := verdict(r.Overall)
			b.WriteString("[![Overall " + strconv.Itoa(r.Overall) + " of 100](" + cardMark(r) + ")](" + link + ")\n\n")
			b.WriteString("### [" + shortName(r.PkgPath) + "](" + link + ")\n\n")
			b.WriteString("**" + v + "**. " + countFindings(r) + ".\n\n")
			if len(r.Funcs) > 0 {
				b.WriteString("Slowest call: " + prettyClass(worstFunc(r)) + "\n\n")
			}
		} else {
			b.WriteString("### [" + shortName(r.PkgPath) + "](" + link + ")\n\n")
			b.WriteString("**" + stateTitle(r) + ".** " + stateSentence(r) + "\n\n")
		}
		b.WriteString("Version " + strconv.Itoa(r.Version) + " · [history](" + self + ":pkg/" + r.PkgPath + ")\n\n")
		b.WriteString("Reported by `" + r.Submitter.String()[:10] + "…` · " + rerunLabel(r) + "\n\n")
		b.WriteString("</gno-frame>\n")
	}
	b.WriteString("</gno-columns>\n")
	b.WriteString(page.Nav(""))
	return b.String()
}

// ---- report ----

func renderReport(id int) string {
	r := GetReport(id)
	if r == nil {
		return notFound("There is no report " + strconv.Itoa(id) + " on this board.")
	}
	var b strings.Builder
	b.WriteString("[Board](" + self + ") / [" + shortName(r.PkgPath) + "](" + self + ":pkg/" + r.PkgPath + ") / report " + strconv.Itoa(r.ID) + "\n\n")
	b.WriteString("# " + shortName(r.PkgPath) + "\n\n")
	if !r.Revealed {
		return renderSealed(&b, r)
	}
	b.WriteString("![Overall " + strconv.Itoa(r.Overall) + ", security " + strconv.Itoa(r.Security) + ", state " + strconv.Itoa(r.State) +
		", cost " + strconv.Itoa(r.Cost) + ", quality " + strconv.Itoa(r.Quality) + "](" + hallmarkStrip(r) + ")\n\n")
	kind, v := verdict(r.Overall)
	b.WriteString("> [!" + kind + "]\n> **" + v + ".** " + countFindings(r) + ".\n\n")

	b.WriteString("<gno-columns>\n**Package**\n\n`" + displayPath(r.PkgPath) + "`\n<gno-columns-sep />\n")
	b.WriteString("**Version**\n\n[" + strconv.Itoa(r.Version) + "](" + self + ":pkg/" + r.PkgPath + ")\n<gno-columns-sep />\n")
	b.WriteString("**Source sha256**\n\n`" + r.SourceHash[:16] + "…`\n<gno-columns-sep />\n")
	where := "block " + group(r.Height)
	if r.Height == 0 {
		where = "local chain"
	}
	b.WriteString("**Reported by**\n\n`" + r.Submitter.String()[:10] + "…`, " + where + "\n</gno-columns>\n\n")
	b.WriteString("> [!NOTE]\n> **Reported by `" + r.Submitter.String() + "`.** The board stored what this wallet sent; it did not re-run the audit. ")
	b.WriteString("The source hash ties the report to exact code: re-run it with `assayer verify " + strconv.Itoa(r.ID) + "`, ")
	b.WriteString("which fetches the deployed code, checks the hash and repeats the audit with the workload below. ")
	b.WriteString(rerunSentence(r) + "\n\n")
	writeAttesters(&b, r)

	if len(r.Funcs) > 0 {
		b.WriteString("## Gas as the state grows\n\n")
		b.WriteString("| Function | Grows as | Gas at n | Per extra item | Storage per call |\n|---|---|---:|---:|---:|\n")
		for _, f := range r.Funcs {
			b.WriteString("| `" + f.Name + "` | **" + prettyClass(f.Class) + "** | " + fmtGas(f.GasAtMaxN) + " at " + strconv.Itoa(f.MaxN) +
				" | " + fmtGas(f.GasPerItem) + " | " + group(f.StorageBytes) + " B |\n")
		}
		b.WriteString("\n")
	}
	if len(r.Findings) > 0 {
		b.WriteString("## Findings\n\n| | Finding | Where |\n|---|---|---|\n")
		for _, f := range r.Findings {
			b.WriteString("| ![" + f.Severity + "](" + sevMark(f.Severity) + ") | **" + ruleTitle(f.Rule) + "** " + f.Rule + ", " + f.Severity +
				" | `" + f.File + ":" + strconv.Itoa(f.Line) + "` |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Reproduce\n\n")
	b.WriteString("Tool `" + r.Tool + "` · result sha256 `" + shortHash(sha(r.result())) + "` · commitment `" + shortHash(r.ResultCommit) + "`\n\n")
	b.WriteString("```\nassayer verify " + strconv.Itoa(r.ID) + " -board " + strings.TrimPrefix(self, "/") + "\n```\n\n")
	if r.Workload != "" {
		b.WriteString("Gas was measured offline with `gno test` on this workload (the same bytes `assayer verify` uses):\n\n")
		b.WriteString("```json\n" + r.Workload + "\n```\n\n")
	} else {
		b.WriteString("No gas workload was published with this report, so only the findings and the static scores can be re-run.\n\n")
	}
	b.WriteString("The fix for each rule: `assayer explain <rule>`.\n")
	return b.String()
}

// renderSealed is the report page before the result is public.
func renderSealed(b *strings.Builder, r *Report) string {
	kind := "NOTE"
	if StateOf(r) == StateUnrevealed {
		kind = "CAUTION"
	}
	b.WriteString("> [!" + kind + "]\n> **" + stateTitle(r) + ".** " + stateSentence(r) + "\n\n")
	b.WriteString("<gno-columns>\n**Package**\n\n`" + displayPath(r.PkgPath) + "`\n<gno-columns-sep />\n")
	b.WriteString("**Version**\n\n[" + strconv.Itoa(r.Version) + "](" + self + ":pkg/" + r.PkgPath + ")\n<gno-columns-sep />\n")
	b.WriteString("**Source sha256**\n\n`" + r.SourceHash[:16] + "…`\n<gno-columns-sep />\n")
	b.WriteString("**Reported by**\n\n`" + r.Submitter.String()[:10] + "…`, block " + group(r.Height) + "\n</gno-columns>\n\n")
	b.WriteString("| Step | Blocks |\n|---|---|\n")
	b.WriteString("| Attest (other wallets, result sealed) | " + group(r.Height) + " to " + group(r.OpenUntil) + " |\n")
	b.WriteString("| Reveal (submitter) | " + group(r.OpenUntil+1) + " to " + group(r.RevealBy) + " |\n")
	b.WriteString("| Open (each attester) | after the reveal |\n\n")
	b.WriteString(strconv.Itoa(r.Sealed.Size()) + " sealed attestation(s). Commitment `" + shortHash(r.ResultCommit) + "`, tool `" + r.Tool + "`.\n\n")
	if StateOf(r) == StateOpen {
		b.WriteString("## Attest\n\nRe-run the audit on the same source and send a sealed attestation from your own wallet:\n\n")
		b.WriteString("```\nassayer attest " + strconv.Itoa(r.ID) + " -board " + strings.TrimPrefix(self, "/") + "\n```\n\n")
	}
	if r.Workload != "" {
		b.WriteString("Gas workload:\n\n```json\n" + r.Workload + "\n```\n")
	}
	return b.String()
}

// stateTitle names a report's state for readers.
func stateTitle(r *Report) string {
	switch StateOf(r) {
	case StateOpen:
		return "Sealed, open for attestations"
	case StateReveal:
		return "Waiting for the reveal"
	case StateUnrevealed:
		return "Never revealed"
	}
	return "Revealed"
}

// stateSentence explains a report's state in one sentence.
func stateSentence(r *Report) string {
	switch StateOf(r) {
	case StateOpen:
		return "Other wallets can attest until block " + group(r.OpenUntil) + "; the result is public after that."
	case StateReveal:
		return "The submitter must reveal the result by block " + group(r.RevealBy) + "."
	case StateUnrevealed:
		return "The submitter did not reveal the result by block " + group(r.RevealBy) + ", so it has no scores. Treat it as withdrawn."
	}
	return rerunSentence(r)
}

// rerunLabel is the short attestation status shown on cards.
func rerunLabel(r *Report) string {
	if !r.Revealed {
		return strconv.Itoa(r.Sealed.Size()) + " sealed"
	}
	n := confirmations(r)
	switch n {
	case 0:
		return "no attestations yet"
	case 1:
		return "attested by 1 other wallet"
	}
	return "attested by " + strconv.Itoa(n) + " other wallets"
}

// rerunSentence states the attestation status on the report page.
func rerunSentence(r *Report) string {
	n := confirmations(r)
	s := "No other wallet attested it."
	if n > 0 {
		s = "Attested by " + strconv.Itoa(n) + " other wallet(s) that committed to this result before it was public."
	}
	if k := r.Sealed.Size(); k > 0 {
		s += " " + strconv.Itoa(k) + " sealed attestation(s) not opened yet."
	}
	return s
}

// writeAttesters lists the wallets whose attestations matched.
func writeAttesters(b *strings.Builder, r *Report) {
	if r.Confirmations.Size() == 0 {
		return
	}
	b.WriteString("**Attested by**\n\n")
	r.Confirmations.IterateByOffset(0, 20, func(addr string, v any) bool {
		b.WriteString("- `" + addr + "`, block " + group(v.(int64)) + "\n")
		return false
	})
	if r.Confirmations.Size() > 20 {
		b.WriteString("- and " + strconv.Itoa(r.Confirmations.Size()-20) + " more\n")
	}
	b.WriteString("\n")
}

func shortHash(h string) string {
	if len(h) < 16 {
		return h
	}
	return h[:16] + "…"
}

// ---- package history ----

func renderPkg(pkgPath, path string) string {
	versions := versionsOf(pkgPath)
	if versions == nil {
		return notFound("No audits of `" + pkgPath + "` on this board.")
	}
	var b strings.Builder
	b.WriteString("[Board](" + self + ") / package\n\n")
	b.WriteString("# " + shortName(pkgPath) + "\n\n`" + displayPath(pkgPath) + "` · " + strconv.Itoa(versions.Size()) + " audited versions\n\n")
	b.WriteString(renderBadge(pkgPath) + "\n\n")

	offset, limit := pager.Parse(path)
	page := pager.Of(versions, offset, limit, true)

	// Score trend, oldest first, over the versions on this page.
	if len(page.Items) > 1 && revealedOn(page) > 1 {
		scores := make([]int, 0, len(page.Items))
		first := 0
		for i := len(page.Items) - 1; i >= 0; i-- {
			if r, ok := page.Items[i].Value.(*Report); ok && r.Revealed {
				if first == 0 {
					first = r.Version
				}
				scores = append(scores, r.Overall)
			}
		}
		b.WriteString("![Overall score by version](" + trend(scores, first) + ")\n\n")
	}

	b.WriteString("| | Version | Findings | Gas against the previous version | Report |\n|---|---|---|---|---|\n")
	for _, it := range page.Items {
		r, ok := it.Value.(*Report)
		if !ok {
			continue
		}
		var prev *Report
		if r.Version > 1 {
			prev, _ = versions.Get(pad(r.Version - 1)).(*Report)
		}
		var deltas []string
		for _, f := range r.Funcs {
			if d := delta(prev, f); d != "—" && d != "=" {
				deltas = append(deltas, "`"+f.Name+"` "+d)
			}
		}
		if len(deltas) == 0 {
			deltas = append(deltas, "no change")
		}
		if !r.Revealed {
			b.WriteString("| | " + strconv.Itoa(r.Version) + " | " + stateTitle(r) + " | — | [report " + strconv.Itoa(r.ID) + "](" + self + ":report/" + strconv.Itoa(r.ID) + ") |\n")
			continue
		}
		b.WriteString("| ![" + strconv.Itoa(r.Overall) + "](" + miniMark(r.Overall) + ") | " + strconv.Itoa(r.Version) + " | " + countFindings(r) +
			" | " + strings.Join(deltas, ", ") + " | [report " + strconv.Itoa(r.ID) + "](" + self + ":report/" + strconv.Itoa(r.ID) + ") |\n")
	}
	b.WriteString(page.Nav("pkg/" + pkgPath))
	return b.String()
}

// ---- badge ----

func renderBadge(pkgPath string) string {
	r := LatestRevealed(pkgPath)
	if r == nil {
		return "**Assayer**: no revealed audit yet"
	}
	return "**Assayer " + strconv.Itoa(r.Overall) + "/100** · slowest call: " + prettyClass(worstFunc(r)) +
		" · v" + strconv.Itoa(r.Version) + " · [report](" + self + ":report/" + strconv.Itoa(r.ID) + ")"
}

// ---- helpers ----

var classRank = map[string]int{
	"?": 0, "O(1)": 1, "O(log n)": 2, "O(n)": 3, "O(n log n)": 4, "O(n^2)": 5,
}

func worstFunc(r *Report) string {
	if len(r.Funcs) == 0 {
		return "—"
	}
	worst := r.Funcs[0]
	for _, f := range r.Funcs[1:] {
		if classRank[f.Class] > classRank[worst.Class] ||
			(classRank[f.Class] == classRank[worst.Class] && f.GasAtMaxN > worst.GasAtMaxN) {
			worst = f
		}
	}
	return worst.Name + " " + worst.Class
}

func delta(prev *Report, f FuncBench) string {
	if prev == nil {
		return "—"
	}
	for _, p := range prev.Funcs {
		if p.Name != f.Name {
			continue
		}
		if p.MaxN != f.MaxN || p.GasAtMaxN == 0 {
			return "n changed"
		}
		pct := (f.GasAtMaxN - p.GasAtMaxN) * 100 / p.GasAtMaxN
		switch {
		case pct > 0:
			return "▲ +" + strconv.FormatInt(pct, 10) + "%"
		case pct < 0:
			return "▼ " + strconv.FormatInt(pct, 10) + "%"
		}
		return "="
	}
	return "new"
}

func fmtGas(g int64) string {
	switch {
	case g >= 1000000000:
		return strconv.FormatInt(g/1000000000, 10) + "." + strconv.FormatInt((g%1000000000)/100000000, 10) + "B"
	case g >= 1000000:
		return strconv.FormatInt(g/1000000, 10) + "." + strconv.FormatInt((g%1000000)/100000, 10) + "M"
	case g >= 1000:
		return strconv.FormatInt(g/1000, 10) + "." + strconv.FormatInt((g%1000)/100, 10) + "k"
	}
	return strconv.FormatInt(g, 10)
}

// ruleTitle names a rule for readers who do not know the ids.
func ruleTitle(id string) string {
	switch id {
	case "AS-S01":
		return "Coins sent with no caller check"
	case "AS-S02":
		return "Mint with no caller check"
	case "AS-S03":
		return "Balance decreased without a check"
	case "AS-S04":
		return "Deposit credited from an argument"
	case "AS-S05":
		return "Block height used as randomness"
	case "AS-S06":
		return "Admin-looking function open to anyone"
	case "AS-S07":
		return "Admin that can never change"
	case "AS-S08":
		return "Unchecked type assertion on state"
	case "AS-S09":
		return "Address argument not validated"
	case "AS-T01":
		return "Slice or map state re-saved on every write"
	case "AS-T02":
		return "Unbounded string stored"
	case "AS-T03":
		return "Slice delete by shifting"
	case "AS-T04":
		return "Unbounded slice argument"
	case "AS-G01":
		return "Loop over all of the state"
	case "AS-G02":
		return "Render walks all the state"
	case "AS-G03":
		return "String built with += in a loop"
	case "AS-G04":
		return "Nested loops over state, O(n²)"
	case "AS-Q01":
		return "No tests"
	case "AS-Q02":
		return "Exported function without a comment"
	case "AS-Q03":
		return "No README"
	case "AS-Q04":
		return "gno lint error"
	}
	return id
}

func revealedOn(p pager.Page) int {
	n := 0
	for _, it := range p.Items {
		if r, ok := it.Value.(*Report); ok && r.Revealed {
			n++
		}
	}
	return n
}
