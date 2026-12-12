package stiles

import (
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
)

// The external interface: non-crossing, read-only, callable from other
// realms and through qeval.

// StatusOf returns the realm's primary status (UNREGISTERED if unknown).
func StatusOf(path string) string {
	r, _ := getRealm(path)
	return computeStatus(r)
}

// IsVerified is true only for VERIFIED.
func IsVerified(path string) bool { return StatusOf(path) == StatusVerified }

// Flags returns the status flags, e.g. RULE_CHANGE_PENDING.
func Flags(path string) []string {
	r, _ := getRealm(path)
	return computeFlags(r)
}

// ActiveRules returns a copy of the active rule set. Panics if unregistered.
func ActiveRules(path string) rules.RuleSet {
	r := mustRealm(path)
	return r.Versions[activeVersion(r)-1].RuleSet.Copy()
}

// ActiveVersion returns the active rule version number. Panics if unregistered.
func ActiveVersion(path string) int { return activeVersion(mustRealm(path)) }

// PendingRules returns the pending version and its activation height, or (0, 0).
func PendingRules(path string) (int, int64) {
	r := mustRealm(path)
	v, ok := pendingVersion(r)
	if !ok {
		return 0, 0
	}
	return v, r.Versions[v-1].ActivateAt
}

// RulesText returns the canonical text of rule version v.
func RulesText(path string, v int) string {
	r := mustRealm(path)
	if v < 1 || v > len(r.Versions) {
		fail(ErrRulesParse, "no version "+strconv.Itoa(v))
	}
	return r.Versions[v-1].RuleSet.Encode()
}

// OpenFindings counts findings at or above min. Findings never close.
func OpenFindings(path string, min spec.Severity) int {
	r, ok := getRealm(path)
	if !ok {
		return 0
	}
	return countFindings(r, min, spec.Critical)
}

// Latest returns the newest integrity record. Panics if unregistered.
func Latest(path string) Record {
	r := mustRealm(path)
	return decodeRecord(path, r.records.at(r.records.size()-1))
}

// RecordsText dumps records [from, from+limit) one per line, oldest first:
// seq|kind|ref|ruleVersion|suiteVersion|height|prevHash|hash.
// Anyone can recompute every hash from it with RecordHash's formula.
func RecordsText(path string, from, limit int) string {
	r := mustRealm(path)
	if from < 1 {
		from = 1
	}
	if limit < 1 || limit > 100 {
		limit = 100
	}
	lines := []string{}
	for i := from - 1; i < r.records.size() && i < from-1+limit; i++ {
		lines = append(lines, r.records.at(i))
	}
	return strings.Join(lines, "\n")
}

// SuiteText lists the suite, one "hash class canonical-text" line per scenario.
func SuiteText(path string) string {
	r := mustRealm(path)
	lines := []string{}
	for _, e := range r.Suite {
		lines = append(lines, e.Hash+" "+e.Class+" "+e.Text)
	}
	return strings.Join(lines, "\n")
}

// SuiteVersionOf returns the suite version.
func SuiteVersionOf(path string) int { return mustRealm(path).SuiteVersion }

// SuccessorOf and PredecessorOf return the links ("" if none).
func SuccessorOf(path string) string   { return mustRealm(path).Next }
func PredecessorOf(path string) string { return mustRealm(path).Prev }

// AdminOf returns the realm's admin address.
func AdminOf(path string) address { return mustRealm(path).Admin }

// RunTrace returns a run's evidence text, identical to what Simulate
// printed for the same scenario under the same rule version.
func RunTrace(id string) string {
	run, ok := getRun(id)
	if !ok {
		fail(ErrUnknownRun, id)
	}
	return run.Trace
}

// RunSummary is one line: id realm verdict firstFailStep(1-based, 0 if none)
// invariant severity ruleVersion suiteVersion height evidenceHash.
func RunSummary(id string) string {
	run, ok := getRun(id)
	if !ok {
		fail(ErrUnknownRun, id)
	}
	inv := run.Invariant
	if inv == "" {
		inv = "-"
	}
	return strings.Join([]string{run.ID, run.Realm, run.Verdict, strconv.Itoa(run.FirstFailStep + 1), inv,
		run.Severity.String(), strconv.Itoa(run.RuleVersion), strconv.Itoa(run.SuiteVersion),
		strconv.FormatInt(run.Height, 10), run.EvidenceHash}, " ")
}

// RecentRuns lists up to limit run IDs for the realm, newest first.
func RecentRuns(path string, limit int) []string {
	r := mustRealm(path)
	if limit < 1 || limit > 50 {
		limit = 50
	}
	var out []string
	for i := r.runs.size() - 1; i >= 0 && len(out) < limit; i-- {
		line := r.runs.at(i)
		out = append(out, line[:strings.Index(line, "|")])
	}
	return out
}

// RunCount returns how many runs the realm has.
func RunCount(path string) int { return mustRealm(path).runs.size() }

// RecordCount returns how many integrity records the realm has.
func RecordCount(path string) int { return mustRealm(path).records.size() }

// FindingIDs lists the realm's findings, oldest first.
func FindingIDs(path string) []string {
	r := mustRealm(path)
	out := make([]string, 0, r.findings.size())
	for i := 0; i < r.findings.size(); i++ {
		line := r.findings.at(i)
		out = append(out, line[:strings.Index(line, "|")])
	}
	return out
}

// FindingText is one line: id realm invariant severity scenarioHash runID ruleVersion confirmedAt.
func FindingText(id string) string {
	f, ok := getFinding(id)
	if !ok {
		fail(ErrUnknownFinding, id)
	}
	return strings.Join([]string{f.ID, f.Realm, f.Invariant, f.Severity.String(), f.Scenario, f.RunID,
		strconv.Itoa(f.RuleVersion), strconv.FormatInt(f.ConfirmedAt, 10)}, " ")
}
