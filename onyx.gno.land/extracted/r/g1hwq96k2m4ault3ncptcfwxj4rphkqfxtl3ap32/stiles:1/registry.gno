package stiles

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/rules"
	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/spec"
)

// Register records the calling realm. Only a realm can register, and only
// itself: the registered path is the caller's own package path.
//
// prev names a predecessor this realm fixes. The link only takes effect when
// the predecessor's admin confirms it with ConfirmSuccessor, so no other realm
// can claim or block a successor link.
func Register(cur realm, admin address, engine, harness string, f spec.Factory,
	ledger func(from, limit int) []rules.ActionRecord, rulesText string, minDelay int64, prev string) {
	caller := cur.Previous()
	path := caller.PkgPath()
	if caller.IsUser() || !caller.IsCode() || path == "" || strings.Contains(path, "#") {
		fail(ErrNotRealm, "")
	}
	if _, ok := getRealm(path); ok {
		fail(ErrDuplicate, path)
	}
	if !isPurePath(engine) {
		fail(ErrBadPath, "engine must be a gno.land/p/ package path")
	}
	if !isPurePath(harness) {
		fail(ErrBadPath, "harness must be a gno.land/p/ package path")
	}
	if !admin.IsValid() {
		fail(ErrBadAdmin, "")
	}
	if f == nil {
		fail(ErrNilFactory, "")
	}
	if ledger == nil {
		fail(ErrNilLedger, "")
	}
	if minDelay < MinDelayFloor || minDelay > MaxMinDelay {
		fail(ErrDelay, "minDelay must be "+strconv.Itoa(MinDelayFloor)+".."+strconv.Itoa(MaxMinDelay)+" blocks")
	}
	rs, err := rules.Parse(rulesText)
	if err != nil {
		fail(ErrRulesParse, err.Error())
	}
	if prev != "" {
		p, ok := getRealm(prev)
		if !ok {
			fail(ErrUnknownRealm, prev)
		}
		if p.Next != "" {
			fail(ErrAlreadySuperseded, prev)
		}
		if p.Admin != admin {
			fail(ErrSuccessorAdmin, "")
		}
	}

	h := runtime.ChainHeight()
	rs.Version = 1
	r := &Realm{
		Path:         path,
		Engine:       engine,
		Harness:      harness,
		Admin:        admin,
		RegisteredAt: h,
		MinDelay:     minDelay,
		factory:      f,
		ledger:       ledger,
		Versions:     []RuleVersion{{RuleSet: rs, ProposedAt: h, ActivateAt: h, Proposer: admin}},
		Prev:         prev,
		activated:    1,
	}
	realms.Set(path, r)
	// Snapshot the promises now, so pages can show them without running the
	// realm's code. A harness that can't list them is caught at the first run.
	var invs []spec.Invariant
	problem := ""
	if err := safeCall(func() { invs, problem = listInvariants(r, rs) }); err == nil && problem == "" {
		r.promises, r.promisesAt = promisesOf(invs), 1
	}
	appendRecord(r, KindRegistered, engine, 1)
	chain.Emit("Registered", "path", path, "engine", engine, "harness", harness,
		"admin", admin.String(), "prev", prev)
}

// ConfirmSuccessor links prevPath to nextPath. It must be a direct call by
// the predecessor's admin, and nextPath must have named prevPath when it
// registered.
//
// What a successor inherits, and must keep:
//
//   - every regression its predecessor had to keep, back to the first version
//     of the line, plus one new regression for every invariant the
//     predecessor broke (the scenario of that invariant's first finding);
//   - the obligation to check every invariant broken anywhere in the line:
//     its harness must declare each of those invariant IDs, so it can't stop
//     checking the promise that was broken.
//
// So a later version can't come back VERIFIED by reusing a broken engine: the
// attack that broke it travels with the whole line. If the successor's suite
// has no room for every required regression, the link is refused
// (ERR_SUITE_FULL); confirm a successor before adding to its suite. The
// predecessor's other suite scenarios follow while room remains.
func ConfirmSuccessor(cur realm, prevPath, nextPath string) {
	p := mustRealm(prevPath)
	mustAdmin(cur, p)
	n := mustRealm(nextPath)
	if n.Prev != prevPath {
		fail(ErrNotSuccessor, nextPath+" did not name "+prevPath)
	}
	if n.Admin != p.Admin {
		fail(ErrSuccessorAdmin, "")
	}
	if p.Next != "" {
		fail(ErrAlreadySuperseded, prevPath)
	}
	if n.Next != "" {
		fail(ErrSuccessorSuperseded, nextPath)
	}

	// The regressions the predecessor itself had to keep come first, in order.
	var required []SuiteEntry
	for _, hash := range p.required {
		e, ok := suiteEntry(p, hash)
		if !ok {
			fail(ErrScenarioParse, prevPath+" lost required scenario "+hash)
		}
		ce, ok := checkedEntry(e)
		if !ok {
			fail(ErrScenarioParse, prevPath+" has a required scenario that no longer parses")
		}
		required = append(required, ce)
	}
	// One required scenario per broken invariant: an invariant the line broke
	// before keeps the scenario that first broke it. So the required set never
	// outgrows the invariants (at most 9 plus RULES-REPRODUCE, which is
	// MaxSuite) and a long line can always be extended.
	broken := append([]string{}, p.brokenIDs...)
	for _, fi := range p.regress {
		f := decodeFinding(p.Path, p.findings.at(fi))
		if contains(broken, f.Invariant) {
			continue
		}
		broken = append(broken, f.Invariant)
		if hasEntry(required, f.Scenario) {
			continue
		}
		text, ok := scenarioOfRun(p, f.RunID)
		if !ok {
			fail(ErrScenarioParse, "finding "+f.ID+" has no stored run")
		}
		e, ok := checkedEntry(SuiteEntry{Hash: f.Scenario, Class: suiteClass(p, f.Scenario), Text: text})
		if !ok {
			fail(ErrScenarioParse, "finding "+f.ID+" has a scenario that no longer parses")
		}
		required = append(required, e)
	}

	var must []SuiteEntry
	for _, e := range required {
		if !inSuite(n, e.Hash) {
			must = append(must, e)
		}
	}
	if len(n.Suite)+len(must) > MaxSuite {
		fail(ErrSuiteFull, nextPath+" needs room for "+plural(len(must), "required regression scenario")+
			" from "+prevPath+"'s line but has "+strconv.Itoa(MaxSuite-len(n.Suite))+" free")
	}
	// The successor must still check every promise its line broke.
	// (RULES-REPRODUCE is Stiles's own, so every realm checks it.)
	var declared []string
	for _, id := range broken {
		if id != InvRulesReproduce {
			declared = append(declared, id)
		}
	}
	if len(declared) > 0 {
		var invs []spec.Invariant
		problem := ""
		if err := safeCall(func() { invs, problem = listInvariants(n, n.Versions[activeVersion(n)-1].RuleSet) }); err != nil {
			problem = err.Error()
		}
		if problem != "" {
			fail(ErrHarness, nextPath+": "+problem)
		}
		for _, id := range declared {
			if !declares(invs, id) {
				fail(ErrMissingInvariant, nextPath+"'s harness does not check "+id+", which "+prevPath+"'s line broke")
			}
		}
	}

	added := 0
	for _, e := range must {
		n.Suite = append(n.Suite, e)
		added++
	}
	for _, e := range p.Suite {
		if ce, ok := checkedEntry(e); ok && addInherited(n, ce) {
			added++
		}
	}
	if added > 0 {
		n.SuiteVersion++
	}
	n.required = n.required[:0]
	for _, e := range required {
		n.required = append(n.required, e.Hash)
	}
	n.brokenIDs = broken
	p.Next = nextPath
	appendRecord(p, KindSuccessor, nextPath, activeVersion(p))
	appendRecord(n, KindSuccessor, prevPath+" (inherited "+strconv.Itoa(added)+" scenarios, "+
		strconv.Itoa(len(required))+" required)", activeVersion(n))
	chain.Emit("SuccessorLinked", "prev", prevPath, "next", nextPath, "inherited", strconv.Itoa(added),
		"required", strconv.Itoa(len(required)))
}

func suiteEntry(r *Realm, hash string) (SuiteEntry, bool) {
	for _, e := range r.Suite {
		if e.Hash == hash {
			return e, true
		}
	}
	return SuiteEntry{}, false
}

func declares(invs []spec.Invariant, id string) bool {
	for _, inv := range invs {
		if inv.ID == id {
			return true
		}
	}
	return false
}

// checkedEntry re-canonicalises an inherited scenario: it must parse and
// hash to its recorded hash, or it is not inherited.
func checkedEntry(e SuiteEntry) (SuiteEntry, bool) {
	canon, _, err := spec.Canonical(e.Text)
	if err != nil || ScenarioHash(canon) != e.Hash {
		return SuiteEntry{}, false
	}
	e.Text = canon
	return e, true
}

func hasEntry(list []SuiteEntry, hash string) bool {
	for _, e := range list {
		if e.Hash == hash {
			return true
		}
	}
	return false
}

func addInherited(r *Realm, e SuiteEntry) bool {
	if len(r.Suite) >= MaxSuite || inSuite(r, e.Hash) {
		return false
	}
	r.Suite = append(r.Suite, e)
	return true
}

// suiteClass is the scenario's class in r's suite, or "finding" for a challenge.
func suiteClass(r *Realm, hash string) string {
	for _, e := range r.Suite {
		if e.Hash == hash {
			return e.Class
		}
	}
	return "finding"
}

// scenarioOfRun reads the canonical scenario text from a run's trace.
func scenarioOfRun(r *Realm, runID string) (string, bool) {
	run, ok := findRun(r, runID)
	if !ok {
		return "", false
	}
	for _, line := range strings.Split(run.Trace, "\n") {
		if strings.HasPrefix(line, "scenario ") {
			return line[len("scenario "):], true
		}
	}
	return "", false
}

// isPurePath accepts gno.land/p/<namespace>/<name>[/...] where every segment
// is 1+ of a-z, 0-9, _ and -: a plain package path. The declared engine and
// harness are shown on every page and linked by front ends, so nothing else
// (markup, newlines, "@", "..", other hosts) gets through.
func isPurePath(p string) bool {
	const prefix = "gno.land/p/"
	if len(p) > 200 || !strings.HasPrefix(p, prefix) {
		return false
	}
	segs := strings.Split(p[len(prefix):], "/")
	if len(segs) < 2 {
		return false
	}
	for _, s := range segs {
		if s == "" {
			return false
		}
		for _, c := range s {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
				return false
			}
		}
	}
	return true
}
