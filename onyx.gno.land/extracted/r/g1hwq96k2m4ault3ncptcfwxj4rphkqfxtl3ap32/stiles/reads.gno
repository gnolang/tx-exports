package stiles

import (
	"strconv"
	"strings"

	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/rules"
	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/spec"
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
func PredecessorOf(path string) string { return confirmedPrev(mustRealm(path)) }

// ClaimedPredecessor is the realm this one named when it registered, whether
// or not that realm's admin confirmed it. Anyone can name any predecessor
// whose admin they also name, so only PredecessorOf is a real link.
func ClaimedPredecessor(path string) string { return mustRealm(path).Prev }

// confirmedPrev is r.Prev once the predecessor's admin confirmed the link.
func confirmedPrev(r *Realm) string {
	if r.Prev == "" {
		return ""
	}
	if p, ok := getRealm(r.Prev); ok && p.Next == r.Path {
		return r.Prev
	}
	return ""
}

// VerifiedSince is the block of the suite pass behind a VERIFIED status, or 0
// if the realm is not VERIFIED. A consumer can require a minimum age.
func VerifiedSince(path string) int64 {
	r, ok := getRealm(path)
	if !ok || computeStatus(r) != StatusVerified {
		return 0
	}
	return r.LastPass.Height
}

// Coverage lists the invariant IDs the realm's last snapshot of its promises
// declared (RULES-REPRODUCE last), so a consumer can check the promise it
// relies on is one the realm checks.
func Coverage(path string) []string {
	r := mustRealm(path)
	var out []string
	for _, p := range r.promises {
		out = append(out, p.ID)
	}
	return append(out, InvRulesReproduce)
}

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

// FindingIDs lists all the realm's findings, oldest first. Anyone can file
// findings, so on a busy realm page through them with FindingIDsPage.
func FindingIDs(path string) []string {
	return findingIDs(mustRealm(path), 0, -1)
}

// FindingIDsPage lists findings [from, from+limit), oldest first, at most
// MaxFindingsShown.
func FindingIDsPage(path string, from, limit int) []string {
	r := mustRealm(path)
	if limit < 0 || limit > MaxFindingsShown {
		limit = MaxFindingsShown
	}
	return findingIDs(r, from, limit)
}

// FindingCount returns how many findings the realm has.
func FindingCount(path string) int { return mustRealm(path).findings.size() }

func findingIDs(r *Realm, from, limit int) []string {
	if from < 0 {
		from = 0
	}
	end := r.findings.size()
	if limit >= 0 && from+limit < end {
		end = from + limit
	}
	var out []string
	for i := from; i < end; i++ {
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
