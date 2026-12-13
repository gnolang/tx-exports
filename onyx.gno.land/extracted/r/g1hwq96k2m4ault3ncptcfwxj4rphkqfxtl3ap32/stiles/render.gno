package stiles

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/rules"
	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/spec"
)

// selfPkgPath is this realm's path; deployment rewrites the namespace.
const selfPkgPath = "gno.land/r/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles"

const notProof = "Stiles never says a realm is safe. It says what was tested, under which rules, and what happened."

// Render serves the canonical, wallet-free pages:
//
//	""               registered realms and their status
//	realm/<path>     one realm: status, rules, promises, suite, runs, findings, timeline
//	run/<id>         one run's evidence, with a free reproduction command
//	finding/<id>     one confirmed finding
//	verify/<path>    machine-friendly key: value lines for integrators
func Render(p string) string {
	switch {
	case p == "":
		return renderHome()
	case strings.HasPrefix(p, "realm/"):
		return renderRealm(p[len("realm/"):])
	case strings.HasPrefix(p, "run/"):
		return renderRun(p[len("run/"):])
	case strings.HasPrefix(p, "finding/"):
		return renderFinding(p[len("finding/"):])
	case strings.HasPrefix(p, "verify/"):
		return renderVerify(p[len("verify/"):])
	}
	return "# Not found\n\nUnknown page " + code(safeEcho(p)) + ". Try the [home page](" + webPath("") + ").\n"
}

// ScopeSentence states exactly what the status covers. Every status ships with it.
func ScopeSentence(path string) string {
	r, ok := getRealm(path)
	if !ok {
		return "This realm never registered with Stiles."
	}
	rv := activeVersion(r)
	switch computeStatus(r) {
	case StatusSuperseded:
		return "Replaced by " + r.Next + ". Read the successor's status."
	case StatusViolationConfirmed:
		n := countFindings(r, spec.High, spec.Critical)
		return plural(n, "High or Critical finding") + " confirmed on-chain against declared engine " + r.Engine +
			" via declared harness " + r.Harness + ". The engine is immutable, so only a successor can fix it."
	case StatusRegistered:
		return "Rules v" + strconv.Itoa(rv) + " and harness " + r.Harness + " are published. No suite yet."
	case StatusUntested:
		return "Suite v" + strconv.Itoa(r.SuiteVersion) + " (" + suiteSummary(r) + ") has not passed under rules v" +
			strconv.Itoa(rv) + "."
	case StatusOutdated:
		lp := r.LastPass
		return "Suite v" + strconv.Itoa(lp.SuiteVersion) + " passed under rules v" + strconv.Itoa(lp.RuleVersion) +
			" at block " + i64(lp.Height) + ", but the active rules are now v" + strconv.Itoa(rv) +
			" and the suite is v" + strconv.Itoa(r.SuiteVersion) + ". Run the suite again."
	}
	lp := r.LastPass
	return "Suite v" + strconv.Itoa(lp.SuiteVersion) + " (" + suiteSummary(r) + ") passed under rules v" +
		strconv.Itoa(lp.RuleVersion) + " against declared engine " + r.Engine + " via declared harness " + r.Harness +
		" at block " + i64(lp.Height) + "."
}

var statusMeaning = map[string]string{
	StatusUnregistered:       "The realm never called Register.",
	StatusRegistered:         "Rules and a harness are published; nothing has been tested yet.",
	StatusUntested:           "A suite exists, but it hasn't fully passed under the current rules and suite.",
	StatusVerified:           "Every suite scenario passed under the active rules, and no High or Critical finding exists.",
	StatusOutdated:           "It passed before, but the rules or the suite changed since.",
	StatusViolationConfirmed: "At least one High or Critical promise was broken by a scenario the chain itself executed.",
	StatusSuperseded:         "A successor replaced this version; its findings stay on the record.",
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Stiles\n\n")
	b.WriteString("Realms publish their rules and promises. Anyone can try to break them on-chain, and the chain records who was right. " + notProof + "\n\n")
	b.WriteString("Check a realm: `" + webPath("verify/<realm path>") + "`, or call `stiles.IsVerified(path)` from your realm.\n\n")
	b.WriteString("## Registered realms\n\n")
	if realms.Size() == 0 {
		b.WriteString("No realms yet. Register one from its own code with `stiles.Register`.\n")
		return b.String()
	}
	b.WriteString("| Realm | Status | Rules | Suite | Findings |\n|---|---|---|---|---|\n")
	realms.IterateByOffset(0, MaxRealmsPage, func(path string, v any) bool {
		r := v.(*Realm)
		b.WriteString("| " + link(path, "realm/"+path) + " | **" + computeStatus(r) + "** | v" +
			strconv.Itoa(activeVersion(r)) + " | " + strconv.Itoa(len(r.Suite)) + " scenarios | " +
			strconv.Itoa(r.findings.size()) + " |\n")
		return false
	})
	if n := realms.Size(); n > MaxRealmsPage {
		b.WriteString("\n" + plural(n-MaxRealmsPage, "more realm") + " not listed here; read them all with `RealmsJSON(from, limit)`.\n")
	}
	return b.String()
}

func renderRealm(path string) string {
	if !validPath(path) {
		return invalidPath(path)
	}
	r, ok := getRealm(path)
	if !ok {
		return "# " + path + "\n\n**UNREGISTERED**. " + statusMeaning[StatusUnregistered] +
			" A realm registers itself by calling `stiles.Register` from its own code.\n"
	}
	status := computeStatus(r)
	rv := activeVersion(r)
	var b strings.Builder
	b.WriteString("# " + path + "\n\n")
	b.WriteString("**" + status + "**: " + ScopeSentence(path) + "\n\n")
	b.WriteString("> " + statusMeaning[status] + " " + notProof + "\n\n")
	if flags := computeFlags(r); len(flags) > 0 {
		b.WriteString("Flags: " + code(strings.Join(flags, ", ")) + "\n\n")
	}
	admin := code(r.Admin.String())
	if !r.AdminActed {
		admin += " (named by the realm; unconfirmed until this address makes an admin call)"
	}
	b.WriteString("| Engine (declared) | Harness (declared) | Admin | Registered | Min rule delay |\n|---|---|---|---|---|\n")
	b.WriteString("| " + code(r.Engine) + " | " + code(r.Harness) + " | " + admin +
		" | block " + i64(r.RegisteredAt) + " | " + i64(r.MinDelay) + " blocks |\n\n")
	b.WriteString("The engine and harness paths are what the realm declared when it registered; Stiles runs the harness factory it was given and can't check which package that function came from.\n\n")
	if prev := confirmedPrev(r); prev != "" {
		b.WriteString("Predecessor: " + link(prev, "realm/"+prev) + "\n\n")
	} else if r.Prev != "" {
		b.WriteString("Claims to succeed " + code(r.Prev) + " (not confirmed by that realm's admin, so not a link)\n\n")
	}
	if r.Next != "" {
		b.WriteString("Successor: " + link(r.Next, "realm/"+r.Next) + "\n\n")
	}

	b.WriteString("## Rules\n\n")
	b.WriteString("Active: **v" + strconv.Itoa(rv) + "** " + code(r.Versions[rv-1].RuleSet.Encode()) + "\n\n")
	b.WriteString(describeRules(r.Versions[rv-1].RuleSet))
	if pv, ok := pendingVersion(r); ok {
		v := r.Versions[pv-1]
		left := v.ActivateAt - runtime.ChainHeight()
		b.WriteString("\n**Pending: v" + strconv.Itoa(pv) + "** activates at block " + i64(v.ActivateAt) +
			" (in " + plural(int(left), "block") + "):\n\n")
		for _, d := range rules.Diff(r.Versions[rv-1].RuleSet, v.RuleSet) {
			b.WriteString("- " + d + "\n")
		}
	}
	first := firstShown(len(r.Versions), MaxVersionsShown)
	if first > 0 {
		b.WriteString("\nThe newest " + strconv.Itoa(MaxVersionsShown) + " of " + plural(len(r.Versions), "version") +
			"; `RulesText(path, v)` reads any of them.\n")
	}
	b.WriteString("\n| Version | Rules | Proposed | Activates | State |\n|---|---|---|---|---|\n")
	for i := first; i < len(r.Versions); i++ {
		v := r.Versions[i]
		state := "superseded"
		switch {
		case v.Cancelled:
			state = "cancelled"
		case i+1 == rv:
			state = "active"
		case v.ActivateAt > runtime.ChainHeight():
			state = "pending"
		}
		b.WriteString("| v" + strconv.Itoa(i+1) + " | " + code(v.RuleSet.Encode()) + " | " + i64(v.ProposedAt) +
			" | " + i64(v.ActivateAt) + " | " + state + " |\n")
	}

	b.WriteString("\n## Promises\n\nThe invariants the harness checks after every step, plus the built-in rules check.\n\n")
	b.WriteString(renderPromises(r))

	b.WriteString("\n## Suite v" + strconv.Itoa(r.SuiteVersion) + "\n\n")
	if len(r.Suite) == 0 {
		b.WriteString("No scenarios yet. The admin adds them with `AddToSuite`.\n")
	} else {
		b.WriteString("| # | Class | Scenario | Under rules v" + strconv.Itoa(rv) + " |\n|---|---|---|---|\n")
		for i, e := range r.Suite {
			res := "not run"
			if run, ok := runFor(r, e.Hash, rv); ok {
				res = link(run.ID+" "+run.Verdict, "run/"+run.ID)
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + e.Class + " | " + code(e.Text) + " | " + res + " |\n")
		}
		b.WriteString("\n[Run the suite](" + txlink.Realm(selfPkgPath).Call("RunSuite", "path", path) + ") (anyone, costs gas)\n")
	}
	b.WriteString("\nTry to break a promise: [run a scenario](" + txlink.Realm(selfPkgPath).Call("Run", "path", path) +
		"), or preview it for free with `Simulate`.\n")

	b.WriteString("\n## Live audit\n\nThe production ledger, read through the realm's own getter and replayed against the published rules. ")
	if a := r.audit; a == nil {
		b.WriteString("Not recorded yet. Replay it for free with `AuditLive`, or save the result on the record with [RecordLiveAudit](" +
			txlink.Realm(selfPkgPath).Call("RecordLiveAudit", "path", path) + ") (anyone, costs gas).\n")
	} else {
		b.WriteString("Recorded at block " + i64(a.At) + " ([advance it](" + txlink.Realm(selfPkgPath).Call("RecordLiveAudit", "path", path) +
			"); `AuditLive` replays the records since, for free):\n\n```\nrecords 1-" + strconv.Itoa(a.Cursor) + ": " +
			plural(a.Mismatches, "mismatch") + "\n")
		for _, l := range a.First {
			b.WriteString(strings.ReplaceAll(l, "`", "'") + "\n")
		}
		b.WriteString("```\n")
	}

	b.WriteString("\n## Findings\n\n")
	if r.findings.size() == 0 {
		b.WriteString("None confirmed.\n")
	} else {
		if r.findings.size() > MaxFindingsShown {
			b.WriteString("The newest " + strconv.Itoa(MaxFindingsShown) + " of " + strconv.Itoa(r.findings.size()) + "; `FindingIDsPage` lists them all.\n\n")
		}
		b.WriteString("| Finding | Invariant | Severity | Run | Rules |\n|---|---|---|---|---|\n")
		for i := firstShown(r.findings.size(), MaxFindingsShown); i < r.findings.size(); i++ {
			f := decodeFinding(path, r.findings.at(i))
			b.WriteString("| " + link(f.ID, "finding/"+f.ID) + " | " + f.Invariant + " | " + f.Severity.String() +
				" | " + link(f.RunID, "run/"+f.RunID) + " | v" + strconv.Itoa(f.RuleVersion) + " |\n")
		}
	}

	b.WriteString("\n## Recent runs\n\n")
	ids := RecentRuns(path, 10)
	if len(ids) == 0 {
		b.WriteString("None yet.\n")
	} else {
		b.WriteString("| Run | Verdict | Rules | Suite | Block |\n|---|---|---|---|---|\n")
		for _, id := range ids {
			run, _ := getRun(id)
			b.WriteString("| " + link(run.ID, "run/"+run.ID) + " | " + run.Verdict + " | v" + strconv.Itoa(run.RuleVersion) +
				" | v" + strconv.Itoa(run.SuiteVersion) + " | " + i64(run.Height) + " |\n")
		}
	}

	b.WriteString("\n## Timeline\n\nThe newest records of the hash-linked history (" + plural(r.records.size(), "record") +
		"; export them all with `RecordsText(path, from, limit)`).\n\n")
	b.WriteString("| # | Block | Kind | Ref | Hash |\n|---|---|---|---|---|\n")
	for i := r.records.size() - 1; i >= 0 && i >= r.records.size()-10; i-- {
		rec := decodeRecord(path, r.records.at(i))
		b.WriteString("| " + i64(rec.Seq) + " | " + i64(rec.Height) + " | " + rec.Kind + " | " + cell(shortHashes(rec.Ref)) +
			" | " + code(short(rec.Hash)) + " |\n")
	}

	b.WriteString("\n## Check it from your realm\n\n```go\nimport \"" + selfPkgPath + "\"\n\nif !stiles.IsVerified(\"" + path +
		"\") {\n\tpanic(\"NOT_VERIFIED: \" + stiles.StatusOf(\"" + path + "\"))\n}\n```\n")
	b.WriteString("\nMachine-readable: " + link("verify page", "verify/"+path) + "\n")
	return b.String()
}

func renderPromises(r *Realm) string {
	if r.promisesAt == 0 {
		return "Not listed yet: Stiles lists the harness's promises when the realm registers and at each run under new rules, and couldn't list them so far.\n"
	}
	var b strings.Builder
	b.WriteString("As listed under rules v" + strconv.Itoa(r.promisesAt) + ".\n\n| ID | Severity | Promise |\n|---|---|---|\n")
	for _, p := range r.promises {
		b.WriteString("| " + cell(p.ID) + " | " + p.Severity.String() + " | " + cell(p.Desc) + " |\n")
	}
	b.WriteString("| " + InvRulesReproduce + " | High | " + rulesReproduceDesc + " |\n")
	return b.String()
}

func renderRun(id string) string {
	run, ok := getRun(id)
	if !ok {
		return "# Run not found\n\nNo run " + code(safeEcho(id)) + ".\n"
	}
	r := mustRealm(run.Realm)
	canon, _ := scenarioOfRun(r, run.ID)
	var b strings.Builder
	b.WriteString("# " + run.ID + ": " + run.Verdict + "\n\n")
	if run.Verdict == VerdictViolation {
		b.WriteString("**" + run.Invariant + "** failed first, at step " + strconv.Itoa(run.FirstFailStep+1) +
			". Failed: " + run.Failed + ". Severity: **" + run.Severity.String() + "**.\n\n")
	} else {
		b.WriteString("Every promise held after every step.\n\n")
	}
	b.WriteString("| Realm | Engine | Harness | Rules | Suite | Block | Runner |\n|---|---|---|---|---|---|---|\n")
	b.WriteString("| " + link(run.Realm, "realm/"+run.Realm) + " | " + code(run.Engine) + " | " + code(run.Harness) +
		" | v" + strconv.Itoa(run.RuleVersion) + " | v" + strconv.Itoa(run.SuiteVersion) + " | " + i64(run.Height) +
		" | " + code(run.Runner.String()) + " |\n\n")
	b.WriteString("Scenario: " + code(canon) + "\n\n")
	b.WriteString("## Trace\n\nThe chain executed these steps inside the transaction, on a fresh sandbox of the engine.\n\n")
	b.WriteString("| Step | Height | Action | Result | Failed | Detail |\n|---|---|---|---|---|---|\n")
	for _, line := range strings.Split(run.Trace, "\n") {
		if !strings.HasPrefix(line, "step ") {
			continue
		}
		b.WriteString(traceRow(line))
	}
	b.WriteString("\nEvidence hash: " + code(run.EvidenceHash) + "\n\n")
	b.WriteString("## Reproduce it yourself\n\nFree and read-only:\n\n")
	if shellSafe(run.Realm) && shellSafe(canon) {
		b.WriteString("```\ngnokey query vm/qeval --remote <rpc> --data '" +
			selfPkgPath + ".Simulate(\"" + run.Realm + "\", \"" + canon + "\")'\n```\n\n")
	} else {
		b.WriteString("This scenario contains characters that can't be shown safely as a shell command; call `Simulate` with the scenario above.\n\n")
	}
	if run.RuleVersion != activeVersion(r) {
		b.WriteString("Rules have changed since this run (now v" + strconv.Itoa(activeVersion(r)) +
			"), so a simulation today uses the new rules. The stored trace above is the record for v" +
			strconv.Itoa(run.RuleVersion) + ".\n")
	} else {
		b.WriteString("The output equals this run's stored trace while rules v" + strconv.Itoa(run.RuleVersion) + " are active.\n")
	}
	return b.String()
}

func renderFinding(id string) string {
	f, ok := getFinding(id)
	if !ok {
		return "# Finding not found\n\nNo finding " + code(safeEcho(id)) + ".\n"
	}
	r := mustRealm(f.Realm)
	canon, _ := scenarioOfRun(r, f.RunID)
	var b strings.Builder
	b.WriteString("# " + f.ID + ": " + f.Invariant + " broken\n\n")
	b.WriteString("**" + f.Severity.String() + "**, confirmed on-chain at block " + i64(f.ConfirmedAt) + " by " +
		link(f.RunID, "run/"+f.RunID) + ". Findings are permanent: the engine is immutable.\n\n")
	b.WriteString("| Realm | Engine | Rules | Scenario |\n|---|---|---|---|\n")
	b.WriteString("| " + link(f.Realm, "realm/"+f.Realm) + " | " + code(r.Engine) + " | v" + strconv.Itoa(f.RuleVersion) +
		" | " + code(canon) + " |\n\n")
	if r.Next != "" {
		b.WriteString("Fixed in a successor? Read " + link(r.Next, "realm/"+r.Next) + ".\n")
	}
	return b.String()
}

func renderVerify(path string) string {
	if !validPath(path) {
		return invalidPath(path)
	}
	r, ok := getRealm(path)
	lines := []string{"path: " + path, "status: " + StatusOf(path), "verified: " + strconv.FormatBool(IsVerified(path))}
	if ok {
		passHeight := "none"
		if r.LastPass != nil {
			passHeight = i64(r.LastPass.Height)
		}
		lines = append(lines,
			"flags: "+strings.Join(computeFlags(r), ","),
			"active_rules: v"+strconv.Itoa(activeVersion(r)),
			"suite_version: "+strconv.Itoa(r.SuiteVersion),
			"suite_size: "+strconv.Itoa(len(r.Suite)),
			"open_high_findings: "+strconv.Itoa(countFindings(r, spec.High, spec.Critical)),
			"open_findings: "+strconv.Itoa(r.findings.size()),
			"last_pass_height: "+passHeight,
			"engine_declared: "+r.Engine,
			"harness_declared: "+r.Harness,
			"successor: "+r.Next,
		)
	}
	lines = append(lines, "scope: "+ScopeSentence(path))
	return "```\n" + strings.Join(lines, "\n") + "\n```\n"
}

// describeRules renders a rule set as plain sentences.
func describeRules(rs rules.RuleSet) string {
	var b strings.Builder
	for _, a := range rs.Actions {
		s := "- " + a.Kind + " earns " + plural(int(a.Points), "point")
		if a.Cooldown > 0 {
			s += ", at most once per " + plural(int(a.Cooldown), "block")
		}
		if a.UniqueNonce {
			s += ", once per nonce"
		}
		b.WriteString(s + "\n")
	}
	if rs.UserCap > 0 {
		b.WriteString("- at most " + plural(int(rs.UserCap), "point") + " per patron\n")
	}
	return b.String()
}

// traceRow turns "step N h=H <action> -> <result>[ | FAIL X | detail]" into a table row.
func traceRow(line string) string {
	rest := line[len("step "):]
	sp := strings.Index(rest, " ")
	step, rest := rest[:sp], rest[sp+1:]
	sp = strings.Index(rest, " ")
	height, rest := strings.TrimPrefix(rest[:sp], "h="), rest[sp+1:]
	action, result, failed, detail := rest, "", "", ""
	if arrow := strings.Index(rest, " -> "); arrow >= 0 {
		action, result = rest[:arrow], rest[arrow+4:]
	}
	if parts := strings.SplitN(result, " | ", 3); len(parts) == 3 {
		result, failed, detail = parts[0], strings.TrimPrefix(parts[1], "FAIL "), parts[2]
	}
	if failed != "" {
		failed = "**" + failed + "**"
	}
	return "| " + step + " | " + height + " | " + code(action) + " | " + cell(result) + " | " + failed + " | " + cell(detail) + " |\n"
}

// runFor finds the run of scenario hash under rule version rv, through the
// realm's dedupe index (an avl tree, so the lookup cost stays logarithmic).
func runFor(r *Realm, hash string, rv int) (*RunRecord, bool) {
	v := r.dedupe.Get(runKey(hash, rv))
	if v == nil {
		return nil, false
	}
	return decodeRun(r, r.runs.at(v.(int))), true
}

func runKey(hash string, rv int) string { return "r|" + hash + "|" + strconv.Itoa(rv) }

// validPath accepts 1-200 characters of A-Z, a-z, 0-9 and _ . / - : the
// shape of a package path. Anything else in a page URL is never echoed raw.
func validPath(p string) bool {
	if len(p) == 0 || len(p) > 200 {
		return false
	}
	for _, c := range p {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '/' || c == '-') {
			return false
		}
	}
	return true
}

func invalidPath(p string) string {
	return "# Not a realm path\n\n" + code(safeEcho(p)) + " is not a package path.\n"
}

// shellSafe reports whether s can sit inside a single-quoted shell argument
// and a double-quoted Gno string unchanged: scenario text and package paths
// only use these characters, since spec.Parse restricts scenario arguments.
func shellSafe(s string) bool {
	for _, c := range s {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == ';' || c == '_' || c == '.' || c == ':' || c == '/' || c == '-') {
			return false
		}
	}
	return true
}

// safeEcho shows untrusted text (a URL argument, a harness message) without
// letting it form Markdown: only letters, digits and a few punctuation marks
// survive, everything else becomes '?', and it is cut to 120 characters.
func safeEcho(s string) string {
	var b strings.Builder
	n := 0
	for _, c := range s {
		if n == 120 {
			b.WriteString("...")
			break
		}
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '_' || c == '.' || c == '/' || c == '-' || c == ':' || c == ',' || c == '=' {
			b.WriteRune(c)
		} else {
			b.WriteRune('?')
		}
		n++
	}
	return b.String()
}

func suiteSummary(r *Realm) string {
	var classes []string
	for _, e := range r.Suite {
		if !contains(classes, e.Class) {
			classes = append(classes, e.Class)
		}
	}
	return plural(len(r.Suite), "scenario") + ": " + strings.Join(classes, ", ")
}

func webPath(page string) string {
	p := strings.TrimPrefix(selfPkgPath, "gno.land")
	if page == "" {
		return p
	}
	return p + ":" + page
}

func link(text, page string) string { return "[" + cell(text) + "](" + webPath(page) + ")" }

func code(s string) string { return "`" + strings.ReplaceAll(s, "`", "'") + "`" }

// cell makes text safe for one Markdown table cell: newlines become spaces
// and every Markdown control character is backslash-escaped, so harness text
// (invariant descriptions, error details) can't form links, HTML or emphasis.
func cell(s string) string {
	var b strings.Builder
	for i, c := range s {
		switch c {
		case '\n', '\r':
			b.WriteRune(' ')
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|', '!', '(', ')', '~',
			':', '@': // ':' and '@' too, so "https://..." and emails don't autolink
			b.WriteRune('\\')
			b.WriteRune(c)
		case '.':
			if i >= 3 && strings.EqualFold(s[i-3:i], "www") { // nor "www.example"
				b.WriteRune('\\')
			}
			b.WriteRune(c)
		default:
			b.WriteRune(c)
		}
	}
	return b.String()
}

func short(h string) string {
	if len(h) < 12 {
		return h
	}
	return h[:6] + "…" + h[len(h)-4:]
}

// shortHashes abbreviates any 64-character hex word, for readable tables.
func shortHashes(s string) string {
	words := strings.Split(s, " ")
	for i, w := range words {
		if len(w) == 64 && strings.Trim(w, "0123456789abcdef") == "" {
			words[i] = short(w)
		}
	}
	return strings.Join(words, " ")
}

func plural(n int, unit string) string {
	if unit == "mismatch" && n != 1 {
		return strconv.Itoa(n) + " mismatches"
	}
	if n == 1 {
		return "1 " + unit
	}
	return strconv.Itoa(n) + " " + unit + "s"
}
