package stiles

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
)

const (
	VerdictPass       = "PASS"
	VerdictViolation  = "VIOLATION"
	InvRulesReproduce = "RULES-REPRODUCE"

	rulesReproduceDesc = "Every score can be recomputed from the published rules"

	maxErrLen    = 120
	maxDetailLen = 300
	maxDescLen   = 160
)

// Run executes a scenario against a fresh sandbox of the realm's engine,
// inside this transaction, and stores the trace. Anyone may call it. Each
// distinct invariant that fails becomes a permanent Finding. The same
// scenario under the same rule version can only be run once per realm.
func Run(cur realm, path, text string) string {
	r := mustRealm(path)
	canon, steps, err := spec.Canonical(text)
	if err != nil {
		fail(ErrScenarioParse, err.Error())
	}
	run, _ := runScenario(r, canon, steps, cur.Previous().Address(), true)
	return run.ID
}

// RunSuite runs every scenario in the realm's suite under the active rules,
// reusing runs already recorded. If all pass and the realm has no High or
// Critical finding, the pass is recorded and the status becomes VERIFIED.
// Returns "PASS n/n", "FAIL k/n" (k = failed scenarios), or
// "BLOCKED n/n: m High or Critical findings" when every scenario passed but
// earlier findings still stand. A suite entry that no longer parses counts as
// failed instead of aborting the transaction (AddToSuite and ConfirmSuccessor
// only store entries that parse, so this is defence in depth).
func RunSuite(cur realm, path string) string {
	r := mustRealm(path)
	if len(r.Suite) == 0 {
		fail(ErrEmptySuite, "")
	}
	runner := cur.Previous().Address()
	failed := 0
	var ids, evidence []string
	for _, e := range r.Suite {
		steps, err := spec.Parse(e.Text)
		if err != nil {
			failed++
			continue
		}
		run, _ := runScenario(r, e.Text, steps, runner, false)
		if run.Verdict != VerdictPass {
			failed++
		}
		ids = append(ids, run.ID)
		evidence = append(evidence, run.ID+" "+run.EvidenceHash)
	}
	n := strconv.Itoa(len(r.Suite))
	rv := activeVersion(r)
	high := countFindings(r, spec.High, spec.Critical)
	if failed == 0 && high == 0 {
		r.LastPass = &PassRef{RuleVersion: rv, SuiteVersion: r.SuiteVersion, Height: runtime.ChainHeight(), Runs: strings.Join(ids, ",")}
		summary := "PASS " + n + "/" + n
		// The record binds every run that passed and its evidence hash, so an
		// exported history can be checked against the stored traces.
		appendRecord(r, KindSuitePass, summary+" runs "+strings.Join(ids, ",")+" evidence "+suiteDigest(evidence), rv)
		chain.Emit("SuiteRun", "path", path, "result", summary, "suiteVersion", strconv.Itoa(r.SuiteVersion))
		return summary
	}
	summary := "FAIL " + strconv.Itoa(failed) + "/" + n
	if failed == 0 {
		summary = "BLOCKED " + n + "/" + n + ": " + plural(high, "High or Critical finding")
	}
	appendRecord(r, KindSuiteFail, summary, rv)
	chain.Emit("SuiteRun", "path", path, "result", summary, "suiteVersion", strconv.Itoa(r.SuiteVersion))
	return summary
}

// Simulate runs a scenario exactly as Run would, under the active rules,
// and writes nothing. Its output equals RunTrace of a later Run of the
// same scenario under the same rule version. Free through qeval.
func Simulate(path, text string) string {
	r := mustRealm(path)
	canon, steps, err := spec.Canonical(text)
	if err != nil {
		fail(ErrScenarioParse, err.Error())
	}
	rv := r.Versions[activeVersion(r)-1]
	return formatTrace(r, execute(r, rv, steps), canon)
}

// runScenario returns the existing run for (realm, scenario, rule version),
// or executes and records a new one with its findings.
func runScenario(r *Realm, canon string, steps []spec.Step, runner address, dupFails bool) (*RunRecord, bool) {
	hash := ScenarioHash(canon)
	v := activeVersion(r)
	if run, ok := runFor(r, hash, v); ok {
		if dupFails {
			fail(ErrDupRun, run.ID)
		}
		return run, true
	}
	sr := execute(r, r.Versions[v-1], steps)
	trace := formatTrace(r, sr, canon)

	runLoc.add(r.Path + "|" + strconv.Itoa(r.runs.size()))
	run := &RunRecord{
		ID:            "run-" + strconv.Itoa(runLoc.size()),
		Realm:         r.Path,
		Engine:        r.Engine,
		Harness:       r.Harness,
		Scenario:      hash,
		RuleVersion:   v,
		SuiteVersion:  r.SuiteVersion,
		Verdict:       sr.Verdict,
		FirstFailStep: sr.FirstFailStep,
		Invariant:     sr.Invariant,
		Severity:      sr.Severity,
		Failed:        strings.Join(sr.Failed, ","),
		Runner:        runner,
		Height:        runtime.ChainHeight(),
		EvidenceHash:  evidenceHash(trace, r.SuiteVersion),
		Trace:         trace,
	}
	idx := r.runs.add(encodeRun(run))
	r.dedupe.Set(runKey(hash, v), idx)
	if r.promisesAt != v {
		r.promises, r.promisesAt = sr.Promises, v
	}
	appendRecord(r, KindRun, run.ID+" "+run.Verdict+" "+run.EvidenceHash, v)
	chain.Emit("RunRecorded", "path", r.Path, "run", run.ID, "verdict", run.Verdict, "scenario", hash)

	for i, inv := range sr.Failed {
		confirmFinding(r, run, inv, sr.Sevs[i])
	}
	return run, false
}

// confirmFinding records a finding once per (realm, invariant, scenario).
func confirmFinding(r *Realm, run *RunRecord, inv string, sev spec.Severity) {
	key := "f|" + inv + "|" + run.Scenario
	if r.dedupe.Has(key) {
		return
	}
	findLoc.add(r.Path + "|" + strconv.Itoa(r.findings.size()))
	f := Finding{
		ID:          "fnd-" + strconv.Itoa(findLoc.size()),
		Realm:       r.Path,
		Invariant:   inv,
		Severity:    sev,
		Scenario:    run.Scenario,
		RunID:       run.ID,
		RuleVersion: run.RuleVersion,
		ConfirmedAt: runtime.ChainHeight(),
	}
	r.findings.add(encodeFinding(f))
	r.dedupe.Set(key, true)
	if !r.dedupe.Has("i|" + inv) { // the first finding for this invariant is its regression
		r.dedupe.Set("i|"+inv, true)
		r.regress = append(r.regress, r.findings.size()-1)
	}
	r.sevCount[int(sev)]++
	appendRecord(r, KindFinding, f.ID+" "+inv+" "+sev.String()+" "+run.ID+" "+run.EvidenceHash, run.RuleVersion)
	chain.Emit("FindingConfirmed", "path", r.Path, "finding", f.ID, "invariant", inv,
		"severity", sev.String(), "run", run.ID)
}

// execute is shared by Run and Simulate. The sandbox h is created here and is
// unreachable after return, so it is never persisted. Sandbox heights are
// relative (start at 1), which makes every run deterministic.
func execute(r *Realm, rv RuleVersion, steps []spec.Step) *sandboxRun {
	h := buildHarness(r, rv.RuleSet)
	invs := collectInvariants(h, rv.RuleSet)
	run := &sandboxRun{
		RuleVersion:   rv.RuleSet.Version,
		RulesText:     rv.RuleSet.Encode(),
		FirstFailStep: -1,
		Verdict:       VerdictPass,
		Promises:      promisesOf(invs[:len(invs)-1]),
	}
	height := int64(1)
	for i, st := range steps {
		tr := StepTrace{Index: i, Actor: st.Actor, Op: st.Op, Args: copyArgs(st.Args), Height: height}
		if st.Op == spec.OpWait {
			height += st.WaitBlocks()
			run.Steps = append(run.Steps, tr)
			continue
		}
		addr, _ := spec.ActorAddress(st.Actor) // spec.Parse accepts known aliases only
		if err := safeApply(h, addr, st.Op, copyArgs(st.Args), height); err != nil {
			tr.Err = traceText(errText(err), maxErrLen)
		}
		var details []string
		var firstSev spec.Severity
		for _, inv := range invs {
			err := safeCheck(inv.Check)
			if err == nil {
				continue
			}
			if len(tr.Failed) == 0 {
				firstSev = inv.Severity
			}
			tr.Failed = append(tr.Failed, inv.ID)
			details = append(details, inv.ID+": "+errText(err))
			if !contains(run.Failed, inv.ID) {
				run.Failed = append(run.Failed, inv.ID)
				run.Sevs = append(run.Sevs, inv.Severity)
			}
		}
		tr.Detail = traceText(strings.Join(details, "; "), maxDetailLen)
		if len(tr.Failed) > 0 && run.FirstFailStep < 0 {
			// The run's severity is the severity of its first failure (spec 7.6).
			run.FirstFailStep, run.Invariant, run.Severity = i, tr.Failed[0], firstSev
			run.Verdict = VerdictViolation
		}
		run.Steps = append(run.Steps, tr)
		height++
	}
	return run
}

func buildHarness(r *Realm, rs rules.RuleSet) spec.Harness {
	var h spec.Harness
	if err := safeCall(func() { h = r.factory() }); err != nil {
		fail(ErrHarness, "factory: "+err.Error())
	}
	if h == nil {
		fail(ErrHarness, "factory returned nil")
	}
	if err := safeCall(func() { h.Reset(rs.Copy()) }); err != nil {
		fail(ErrHarness, "reset: "+err.Error())
	}
	return h
}

// checkInvariants copies and validates a harness's invariant list: at most
// MaxInvariants, IDs of 1-16 characters from A-Z, 0-9 and '-', unique and not
// RULES-REPRODUCE, a defined severity, a Check, and a description of at most
// maxDescLen characters on one line. Harness data is never stored or shown
// unchecked, so it can't corrupt the stored line encodings or the pages.
func checkInvariants(got []spec.Invariant) ([]spec.Invariant, string) {
	if len(got) > spec.MaxInvariants {
		return nil, "more than " + strconv.Itoa(spec.MaxInvariants) + " invariants"
	}
	out := make([]spec.Invariant, 0, len(got)+1)
	seen := map[string]bool{}
	for _, inv := range got {
		switch {
		case !spec.ValidInvariantID(inv.ID) || inv.ID == InvRulesReproduce || seen[inv.ID]:
			return nil, "invariant IDs must be unique, 1-16 of A-Z, 0-9 or '-'"
		case !inv.Severity.Valid():
			return nil, "invariant " + inv.ID + " has an undefined severity"
		case inv.Check == nil:
			return nil, "invariant " + inv.ID + " has no Check"
		case len(inv.Desc) == 0 || len(inv.Desc) > maxDescLen || strings.ContainsAny(inv.Desc, "\n\r|`"):
			return nil, "invariant " + inv.ID + " needs a one-line description of 1-" + strconv.Itoa(maxDescLen) + " characters without | or `"
		}
		seen[inv.ID] = true
		out = append(out, inv)
	}
	return out, ""
}

// listInvariants builds a harness under rs and returns its checked invariants.
func listInvariants(r *Realm, rs rules.RuleSet) ([]spec.Invariant, string) {
	h := buildHarness(r, rs)
	var got []spec.Invariant
	if err := safeCall(func() { got = h.Invariants() }); err != nil {
		return nil, "invariants: " + err.Error()
	}
	return checkInvariants(got)
}

// promisesOf copies the invariants' public part, for the stored snapshot.
func promisesOf(invs []spec.Invariant) []Promise {
	out := make([]Promise, len(invs))
	for i, inv := range invs {
		out[i] = Promise{ID: inv.ID, Severity: inv.Severity, Desc: inv.Desc}
	}
	return out
}

// suiteDigest is hex(sha256) of the "run-id evidence-hash" lines of a suite pass.
func suiteDigest(lines []string) string {
	sum := sha256.Sum256([]byte(strings.Join(lines, "\n")))
	return hex.EncodeToString(sum[:])
}

// collectInvariants checks the harness's invariants and adds
// RULES-REPRODUCE, which recomputes every score from the published rules.
//
// RULES-REPRODUCE is checked after every step, so it is incremental: records
// already replayed are only compared with what was replayed (an engine that
// rewrites its history is replayed again from the start), and new records are
// scored on a rules.Tally. Its verdict is exactly a full rules.Replay's.
func collectInvariants(h spec.Harness, rs rules.RuleSet) []spec.Invariant {
	var got []spec.Invariant
	if err := safeCall(func() { got = h.Invariants() }); err != nil {
		fail(ErrHarness, "invariants: "+err.Error())
	}
	out, problem := checkInvariants(got)
	if problem != "" {
		fail(ErrHarness, problem)
	}
	version := rs.Version
	frozen := rs.Copy()
	lookup := func(v int) (rules.RuleSet, bool) {
		if v != version {
			return rules.RuleSet{}, false
		}
		return frozen, true // Score only reads the rule set
	}
	var (
		tally  = rules.NewTally()
		seen   []rules.ActionRecord // the records replayed so far, as they were
		misses []rules.Mismatch
	)
	return append(out, spec.Invariant{
		ID:       InvRulesReproduce,
		Severity: spec.High,
		Desc:     rulesReproduceDesc,
		Check: func() error {
			log := h.Ledger()
			if !samePrefix(log, seen) {
				tally, seen, misses = rules.NewTally(), nil, nil
			}
			for _, rec := range log[len(seen):] {
				if m, bad := tally.Check(rec, lookup); bad {
					misses = append(misses, m)
				}
				seen = append(seen, rec)
			}
			if len(misses) > 0 {
				msg := misses[0].String()
				if len(misses) > 1 {
					msg += " (+" + strconv.Itoa(len(misses)-1) + " more)"
				}
				return errors.New(msg)
			}
			if !rules.EqualScores(tally.Totals(), h.Scores()) {
				return errors.New("engine scores differ from the ledger's totals")
			}
			return nil
		},
	})
}

// samePrefix reports whether log starts with exactly the records in seen.
func samePrefix(log, seen []rules.ActionRecord) bool {
	if len(log) < len(seen) {
		return false
	}
	for i := range seen {
		if log[i] != seen[i] {
			return false
		}
	}
	return true
}

// formatTrace is the canonical, human-readable evidence for a run. Simulate
// returns it; RunTrace rebuilds it from stored data; EvidenceHash hashes it.
func formatTrace(r *Realm, run *sandboxRun, canon string) string {
	lines := []string{
		"realm " + r.Path,
		"engine " + r.Engine,
		"harness " + r.Harness,
		"rules v" + strconv.Itoa(run.RuleVersion) + " " + run.RulesText,
		"scenario " + canon,
	}
	for _, st := range run.Steps {
		head := "step " + strconv.Itoa(st.Index+1) + " h=" + strconv.FormatInt(st.Height, 10) + " "
		if st.Op == spec.OpWait {
			lines = append(lines, head+"wait "+strings.Join(st.Args, " "))
			continue
		}
		line := head + strings.TrimSpace(st.Actor+" "+st.Op+" "+strings.Join(st.Args, " ")) + " -> "
		if st.Err == "" {
			line += "ok"
		} else {
			line += "rejected: " + st.Err
		}
		if len(st.Failed) > 0 {
			line += " | FAIL " + strings.Join(st.Failed, ",") + " | " + st.Detail
		}
		lines = append(lines, line)
	}
	if run.Verdict == VerdictPass {
		lines = append(lines, "verdict PASS")
	} else {
		lines = append(lines, "verdict VIOLATION at step "+strconv.Itoa(run.FirstFailStep+1)+
			"; failed "+strings.Join(run.Failed, ",")+"; severity "+run.Severity.String())
	}
	return strings.Join(lines, "\n")
}

// evidenceHash binds the trace (realm, engine, harness, rules, scenario,
// every step) and the suite version: hex(sha256(trace + "\nsuite v" + n)).
func evidenceHash(trace string, suiteVersion int) string {
	sum := sha256.Sum256([]byte(trace + "\nsuite v" + strconv.Itoa(suiteVersion)))
	return hex.EncodeToString(sum[:])
}

func safeApply(h spec.Harness, actor address, op string, args []string, height int64) (err error) {
	defer func() {
		if x := recover(); x != nil {
			err = errors.New("PANIC: " + panicText(x))
		}
	}()
	return h.Apply(actor, op, args, height)
}

func safeCheck(check func() error) (err error) {
	defer func() {
		if x := recover(); x != nil {
			err = errors.New("PANIC: " + panicText(x))
		}
	}()
	return check()
}

func safeCall(fn func()) (err error) {
	defer func() {
		if x := recover(); x != nil {
			err = errors.New("PANIC: " + panicText(x))
		}
	}()
	fn()
	return nil
}

func panicText(x any) string {
	switch v := x.(type) {
	case string:
		return v
	case error:
		return errText(v)
	}
	return "non-string panic value"
}

// errText reads a harness-supplied error's message. Error() is harness code,
// so it runs under recover too: a panicking Error can't abort the run.
func errText(err error) (s string) {
	defer func() {
		if x := recover(); x != nil {
			s = "error text unavailable"
		}
	}()
	return err.Error()
}

// traceText keeps harness text from breaking the one-line trace format:
// no newlines, no '|' (the field separator) and no "->" (the result arrow).
func traceText(s string, n int) string {
	s = strings.ReplaceAll(clean(s), "->", "- >")
	return truncate(s, n)
}

func getRun(id string) (*RunRecord, bool) {
	r, i, ok := locate(&runLoc, "run-", id)
	if !ok || i >= r.runs.size() {
		return nil, false
	}
	return decodeRun(r, r.runs.at(i)), true
}

func findRun(r *Realm, id string) (*RunRecord, bool) {
	run, ok := getRun(id)
	if !ok || run.Realm != r.Path {
		return nil, false
	}
	return run, true
}

func getFinding(id string) (Finding, bool) {
	r, i, ok := locate(&findLoc, "fnd-", id)
	if !ok || i >= r.findings.size() {
		return Finding{}, false
	}
	return decodeFinding(r.Path, r.findings.at(i)), true
}

func copyArgs(a []string) []string {
	out := make([]string, len(a))
	copy(out, a)
	return out
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "..."
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
