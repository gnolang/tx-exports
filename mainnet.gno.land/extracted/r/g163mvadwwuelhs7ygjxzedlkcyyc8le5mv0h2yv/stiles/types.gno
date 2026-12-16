package stiles

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
)

// Realm is one registered realm: its declared engine and harness, its
// rulebook history, its suite and its integrity history.
type Realm struct {
	Path         string
	Engine       string // /p/ path of the engine under test
	Harness      string // /p/ path of the harness that drives it
	Admin        address
	RegisteredAt int64
	MinDelay     int64

	factory spec.Factory                               // /p/ top-level func (A1)
	ledger  func(from, limit int) []rules.ActionRecord // realm-declared, read-only use (A5)

	Versions     []RuleVersion // append-only; Versions[i].RuleSet.Version == i+1
	Suite        []SuiteEntry  // at most MaxSuite
	SuiteVersion int

	Prev string // predecessor this realm named at registration (a claim until confirmed)
	Next string // successor, set once its predecessor's admin confirms

	// Carried down the whole lineage at ConfirmSuccessor, so no later
	// version can drop an attack that broke an earlier one.
	required  []string // hashes of suite scenarios this realm must keep
	brokenIDs []string // invariant IDs broken anywhere in its lineage

	// The harness's promises as last listed, under rules v promisesAt, so
	// pages never have to run the realm's code to show them.
	promises   []Promise
	promisesAt int

	audit     *auditState // the recorded live audit (RecordLiveAudit), nil until the first
	activated int         // highest rule version with a RULES_ACTIVATED record

	LastPass   *PassRef // nil until a full suite pass
	LastHash   string
	AdminActed bool // the admin has made at least one admin call (set by mustAdmin)

	// Compact string storage (see state.gno).
	records  lines    // encodeRecord lines, seq = index+1
	runs     lines    // encodeRun: header line, newline, trace
	findings lines    // encodeFinding lines, in confirmation order
	regress  []int    // index of the first finding for each broken invariant, in order (at most MaxSuite)
	dedupe   avl.Tree // "r|scenarioHash|ruleVersion" -> run index; "f|invariant|scenarioHash", "i|invariant" -> true
	sevCount [5]int   // findings per severity, Info..Critical
}

// RuleVersion is one version of the rulebook.
type RuleVersion struct {
	RuleSet    rules.RuleSet
	ProposedAt int64
	ActivateAt int64
	Proposer   address
	Cancelled  bool
}

// SuiteEntry is one scenario in a realm's suite.
type SuiteEntry struct {
	Hash  string
	Class string // e.g. double-claim, replay, boundary
	Text  string // canonical scenario text
}

// PassRef points at the last full suite pass.
type PassRef struct {
	RuleVersion  int
	SuiteVersion int
	Height       int64
	Runs         string // the runs that passed, comma-separated, in suite order
}

// Promise is one invariant as the harness declared it, without its Check.
type Promise struct {
	ID       string
	Severity spec.Severity
	Desc     string
}

// StepTrace is what happened at one step of a sandbox run. It exists only
// while a run executes; the stored evidence is the trace text built from it.
type StepTrace struct {
	Index  int // zero-based; shown one-based everywhere people read it
	Actor  string
	Op     string
	Args   []string
	Height int64    // sandbox height (relative, starts at 1)
	Err    string   // non-empty when the engine rejected the step
	Failed []string // invariant IDs that failed after this step
	Detail string   // the failed invariants' messages, e.g. a Replay mismatch
}

// sandboxRun is the in-memory result of execute. Never stored.
type sandboxRun struct {
	RuleVersion   int
	RulesText     string // canonical text of that version
	Steps         []StepTrace
	Verdict       string
	FirstFailStep int
	Invariant     string
	Severity      spec.Severity
	Failed        []string        // distinct failed invariant IDs, in order of first failure
	Sevs          []spec.Severity // parallel to Failed
	Promises      []Promise       // the harness's invariants for this run, without RULES-REPRODUCE
}

// RunRecord is one execution of a scenario against a fresh sandbox, inside a
// transaction, decoded from its stored line. Trace holds every step as text
// (the same text Simulate prints).
type RunRecord struct {
	ID            string
	Realm         string
	Engine        string
	Harness       string
	Scenario      string // hash of the canonical text
	RuleVersion   int
	SuiteVersion  int
	Verdict       string // PASS | VIOLATION
	FirstFailStep int    // zero-based; -1 if none
	Invariant     string // first invariant to fail
	Severity      spec.Severity
	Failed        string // distinct failed invariant IDs, comma-separated
	Runner        address
	Height        int64
	EvidenceHash  string
	Trace         string
}

// Finding is a confirmed, permanent invariant violation, decoded from its stored line.
type Finding struct {
	ID          string
	Realm       string
	Invariant   string
	Severity    spec.Severity
	Scenario    string // hash
	RunID       string
	RuleVersion int
	ConfirmedAt int64
}

// Record is one entry of a realm's append-only, hash-linked history,
// decoded from its stored line.
type Record struct {
	Seq          int64
	Realm        string
	Kind         string
	Ref          string
	RuleVersion  int
	SuiteVersion int
	Height       int64
	PrevHash     string
	Hash         string
}

// Record kinds.
const (
	KindRegistered     = "REGISTERED"
	KindRulesProposed  = "RULES_PROPOSED"
	KindRulesCancelled = "RULES_CANCELLED"
	KindSuiteAdd       = "SUITE_ADD"
	KindRun            = "RUN"
	KindSuitePass      = "SUITE_PASS"
	KindSuiteFail      = "SUITE_FAIL"
	KindFinding        = "FINDING"
	KindSuccessor      = "SUCCESSOR"
	KindRulesActivated = "RULES_ACTIVATED"
	KindLiveAudit      = "LIVE_AUDIT"
)
