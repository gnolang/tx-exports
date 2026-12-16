package stiles

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
)

// JSON reads for front ends: one free qeval per page. Hand-built, since the
// stdlib has no encoder; every string goes through jsonString.

// MaxRealmsPage and MaxFindingsShown bound what one read returns, so
// registrations or findings filed by anyone can't push a read past the
// node's query limits.
const (
	MaxRealmsPage    = 50
	MaxFindingsShown = 50
	MaxVersionsShown = 20
)

// RealmsJSON lists registered realms, in path order, from offset `from`, at
// most `limit` (1..MaxRealmsPage), with what list pages show:
// {"total":N,"from":F,"height":H,"realms":[...]}. It never runs a realm's own code
// (harness or ledger getter), so one broken realm can't break the list.
func RealmsJSON(from, limit int) string {
	if from < 0 {
		from = 0
	}
	if limit < 1 || limit > MaxRealmsPage {
		limit = MaxRealmsPage
	}
	var items []string
	realms.IterateByOffset(from, limit, func(path string, v any) bool {
		r := v.(*Realm)
		items = append(items, obj(
			"path", jsonString(path),
			"status", jsonString(computeStatus(r)),
			"scope", jsonString(ScopeSentence(path)),
			"flags", strArray(computeFlags(r)),
			"rules", strconv.Itoa(activeVersion(r)),
			"suite", strconv.Itoa(len(r.Suite)),
			"suiteVersion", strconv.Itoa(r.SuiteVersion),
			"findings", strconv.Itoa(r.findings.size()),
			"high", strconv.Itoa(countFindings(r, spec.High, spec.Critical)),
			"latestFinding", latestFindingJSON(r),
			"recordCount", strconv.Itoa(r.records.size()),
			"runCount", strconv.Itoa(r.runs.size()),
			"runs", runsJSON(r, 10),
			"records", recordsJSON(r, 10),
		))
		return false
	})
	return obj("total", strconv.Itoa(realms.Size()), "from", strconv.Itoa(from), "height", i64(runtime.ChainHeight()),
		"realms", "["+strings.Join(items, ",")+"]")
}

// SummaryJSON is everything a realm page shows except the promises, as one
// JSON object. Like RealmsJSON it never runs the realm's own code; "audit" is
// the recorded live audit (AuditLive replays the ledger, separately).
// For an unregistered path it is {"path":...,"status":"UNREGISTERED","scope":...}.
func SummaryJSON(path string) string {
	r, ok := getRealm(path)
	if !ok {
		return obj("path", jsonString(path), "status", jsonString(StatusUnregistered), "scope", jsonString(ScopeSentence(path)))
	}
	h := runtime.ChainHeight()
	rv := activeVersion(r)

	var versions []string // the newest MaxVersionsShown; versionCount has the total
	for i := firstShown(len(r.Versions), MaxVersionsShown); i < len(r.Versions); i++ {
		v := r.Versions[i]
		versions = append(versions, obj("version", strconv.Itoa(i+1), "text", jsonString(v.RuleSet.Encode()),
			"proposedAt", i64(v.ProposedAt), "activateAt", i64(v.ActivateAt), "state", jsonString(versionState(r, i, rv, h))))
	}
	pending := "null"
	if pv, ok := pendingVersion(r); ok {
		pending = obj("version", strconv.Itoa(pv), "activateAt", i64(r.Versions[pv-1].ActivateAt),
			"diff", strArray(rules.Diff(r.Versions[rv-1].RuleSet, r.Versions[pv-1].RuleSet)))
	}

	var suite []string
	for _, e := range r.Suite {
		run, verdict := "null", "null"
		if rr, ok := runFor(r, e.Hash, rv); ok {
			run, verdict = jsonString(rr.ID), jsonString(rr.Verdict)
		}
		suite = append(suite, obj("hash", jsonString(e.Hash), "class", jsonString(e.Class), "text", jsonString(e.Text),
			"run", run, "verdict", verdict))
	}

	var findings []string // the newest MaxFindingsShown, oldest first; findingCount has the total
	for i := firstShown(r.findings.size(), MaxFindingsShown); i < r.findings.size(); i++ {
		findings = append(findings, findingJSON(decodeFinding(path, r.findings.at(i))))
	}

	lastPass := "null"
	if r.LastPass != nil {
		lastPass = obj("ruleVersion", strconv.Itoa(r.LastPass.RuleVersion), "suiteVersion", strconv.Itoa(r.LastPass.SuiteVersion),
			"height", i64(r.LastPass.Height))
	}

	return obj(
		"path", jsonString(path),
		"status", jsonString(computeStatus(r)),
		"scope", jsonString(ScopeSentence(path)),
		"flags", strArray(computeFlags(r)),
		"height", i64(h),
		"engine", jsonString(r.Engine),
		"harness", jsonString(r.Harness),
		"admin", jsonString(r.Admin.String()),
		"adminActed", strconv.FormatBool(r.AdminActed),
		"registeredAt", i64(r.RegisteredAt),
		"minDelay", i64(r.MinDelay),
		"prev", jsonString(confirmedPrev(r)),
		"claimsPrev", jsonString(r.Prev),
		"next", jsonString(r.Next),
		"activeVersion", strconv.Itoa(rv),
		"rules", jsonString(r.Versions[rv-1].RuleSet.Encode()),
		"versions", "["+strings.Join(versions, ",")+"]",
		"versionCount", strconv.Itoa(len(r.Versions)),
		"pending", pending,
		"suiteVersion", strconv.Itoa(r.SuiteVersion),
		"suite", "["+strings.Join(suite, ",")+"]",
		"lastPass", lastPass,
		"findings", "["+strings.Join(findings, ",")+"]",
		"findingCount", strconv.Itoa(r.findings.size()),
		"high", strconv.Itoa(countFindings(r, spec.High, spec.Critical)),
		"runCount", strconv.Itoa(r.runs.size()),
		"runs", runsJSON(r, 50),
		"recordCount", strconv.Itoa(r.records.size()),
		"records", recordsJSON(r, 20),
		"audit", auditJSON(r),
		"verifiedSince", i64(VerifiedSince(path)),
	)
}

// PromisesJSON lists the promises Stiles last listed from the harness (at
// registration, and at the first run under each new rule version), plus
// RULES-REPRODUCE: {"promises":[{id,severity,desc}],"ruleVersion":n,"error":""}.
// It never runs the realm's code; "error" says when nothing was listed yet.
func PromisesJSON(path string) string {
	r := mustRealm(path)
	var items []string
	for _, p := range r.promises {
		items = append(items, obj("id", jsonString(p.ID), "severity", jsonString(p.Severity.String()),
			"desc", jsonString(p.Desc)))
	}
	items = append(items, obj("id", jsonString(InvRulesReproduce), "severity", jsonString(spec.High.String()),
		"desc", jsonString(rulesReproduceDesc)))
	problem := ""
	if r.promisesAt == 0 {
		problem = "the harness's promises have not been listed yet"
	}
	return obj("promises", "["+strings.Join(items, ",")+"]", "ruleVersion", strconv.Itoa(r.promisesAt),
		"error", jsonString(problem))
}

// auditJSON is the recorded live audit, or null.
func auditJSON(r *Realm) string {
	a := r.audit
	if a == nil {
		return "null"
	}
	return obj("records", strconv.Itoa(a.Cursor), "mismatches", strconv.Itoa(a.Mismatches),
		"first", strArray(a.First), "height", i64(a.At))
}

// RecordsJSON lists records [from, from+limit) oldest first, at most 100,
// for paging through and exporting a realm's whole history.
func RecordsJSON(path string, from, limit int) string {
	r := mustRealm(path)
	if from < 1 {
		from = 1
	}
	if limit < 1 || limit > 100 {
		limit = 100
	}
	var out []string
	for i := from - 1; i < r.records.size() && i < from-1+limit; i++ {
		out = append(out, recordJSON(decodeRecord(path, r.records.at(i))))
	}
	return obj("total", strconv.Itoa(r.records.size()), "records", "["+strings.Join(out, ",")+"]")
}

// FindingJSON is one finding with its scenario text, or null.
func FindingJSON(id string) string {
	f, ok := getFinding(id)
	if !ok {
		return "null"
	}
	r := mustRealm(f.Realm)
	canon, _ := scenarioOfRun(r, f.RunID)
	return obj("finding", findingJSON(f), "realm", jsonString(f.Realm), "engine", jsonString(r.Engine),
		"harness", jsonString(r.Harness), "scenarioText", jsonString(canon), "confirmedAt", i64(f.ConfirmedAt),
		"next", jsonString(r.Next))
}

func versionState(r *Realm, i, rv int, h int64) string {
	v := r.Versions[i]
	switch {
	case v.Cancelled:
		return "cancelled"
	case i+1 == rv:
		return "active"
	case v.ActivateAt > h:
		return "pending"
	}
	return "superseded"
}

func findingJSON(f Finding) string {
	return obj("id", jsonString(f.ID), "invariant", jsonString(f.Invariant),
		"severity", jsonString(f.Severity.String()), "run", jsonString(f.RunID), "ruleVersion", strconv.Itoa(f.RuleVersion),
		"scenario", jsonString(f.Scenario), "confirmedAt", i64(f.ConfirmedAt))
}

func latestFindingJSON(r *Realm) string {
	if r.findings.size() == 0 {
		return "null"
	}
	return findingJSON(decodeFinding(r.Path, r.findings.at(r.findings.size()-1)))
}

// runsJSON lists up to limit runs, newest first.
func runsJSON(r *Realm, limit int) string {
	var out []string
	for i := r.runs.size() - 1; i >= 0 && len(out) < limit; i-- {
		run := decodeRun(r, r.runs.at(i))
		out = append(out, obj("id", jsonString(run.ID), "verdict", jsonString(run.Verdict),
			"ruleVersion", strconv.Itoa(run.RuleVersion), "suiteVersion", strconv.Itoa(run.SuiteVersion), "height", i64(run.Height)))
	}
	return "[" + strings.Join(out, ",") + "]"
}

// recordsJSON lists up to limit records, newest first.
func recordsJSON(r *Realm, limit int) string {
	var out []string
	for i := r.records.size() - 1; i >= 0 && len(out) < limit; i-- {
		out = append(out, recordJSON(decodeRecord(r.Path, r.records.at(i))))
	}
	return "[" + strings.Join(out, ",") + "]"
}

func recordJSON(rec Record) string {
	return obj("seq", i64(rec.Seq), "height", i64(rec.Height), "kind", jsonString(rec.Kind),
		"ref", jsonString(rec.Ref), "hash", jsonString(rec.Hash), "prevHash", jsonString(rec.PrevHash),
		"ruleVersion", strconv.Itoa(rec.RuleVersion), "suiteVersion", strconv.Itoa(rec.SuiteVersion))
}

// RunJSON is one run, with its trace text and scenario.
func RunJSON(id string) string {
	run, ok := getRun(id)
	if !ok {
		return "null"
	}
	r := mustRealm(run.Realm)
	canon, _ := scenarioOfRun(r, run.ID)
	return obj(
		"id", jsonString(run.ID),
		"realm", jsonString(run.Realm),
		"engine", jsonString(run.Engine),
		"harness", jsonString(run.Harness),
		"scenario", jsonString(canon),
		"scenarioHash", jsonString(run.Scenario),
		"ruleVersion", strconv.Itoa(run.RuleVersion),
		"activeVersion", strconv.Itoa(activeVersion(r)),
		"suiteVersion", strconv.Itoa(run.SuiteVersion),
		"verdict", jsonString(run.Verdict),
		"firstFailStep", strconv.Itoa(run.FirstFailStep),
		"invariant", jsonString(run.Invariant),
		"severity", jsonString(run.Severity.String()),
		"failed", jsonString(run.Failed),
		"runner", jsonString(run.Runner.String()),
		"height", i64(run.Height),
		"evidenceHash", jsonString(run.EvidenceHash),
		"trace", jsonString(run.Trace),
	)
}

// obj builds {"k":v,...} from alternating keys and already-encoded values.
func obj(kv ...string) string {
	parts := make([]string, 0, len(kv)/2)
	for i := 0; i+1 < len(kv); i += 2 {
		parts = append(parts, jsonString(kv[i])+":"+kv[i+1])
	}
	return "{" + strings.Join(parts, ",") + "}"
}

func strArray(items []string) string {
	out := make([]string, len(items))
	for i, s := range items {
		out[i] = jsonString(s)
	}
	return "[" + strings.Join(out, ",") + "]"
}

// jsonString quotes s as a JSON string.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteString("\"")
	for _, c := range s {
		switch {
		case c == '"':
			b.WriteString("\\\"")
		case c == '\\':
			b.WriteString("\\\\")
		case c == '\n':
			b.WriteString("\\n")
		case c == '\t':
			b.WriteString("\\t")
		case c < 0x20:
			hex := strconv.FormatInt(int64(c), 16)
			for len(hex) < 4 {
				hex = "0" + hex
			}
			b.WriteString("\\u" + hex)
		default:
			b.WriteRune(c)
		}
	}
	b.WriteString("\"")
	return b.String()
}

// firstShown is the index of the first of the newest `shown` of n items.
func firstShown(n, shown int) int {
	if n > shown {
		return n - shown
	}
	return 0
}
