// Package lintel is the Lintel policy realm: the customs house.
//
// It owns the statute (the registered clauses), the sliding block windows
// that count crossings, the circuit breaker, and the ledger of crossing
// receipts. It never holds funds itself; it decides whether a crossing may
// happen, records the answer, and hands the verdict back to the realm that
// asked.
//
// Evaluation itself lives in the pure package gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel, so
// the policy realm and the treasury realm share exactly one definition of
// what a clause means.
//
// Dependency direction: this realm imports the pure package only. It never
// imports the treasury realm and it never reads a vault balance on its own:
// the caller hands the balance in with every check. That keeps the policy
// realm free of fund knowledge and free of import cycles.
package lintel

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	core "gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
)

// Stable refusal codes raised by the policy realm itself.
//
// The clause codes live in the pure package; these are the codes the realm
// raises around the evaluation.
const (
	// CodeCircuitBreakerTripped is raised while the breaker of a statute
	// is open.
	CodeCircuitBreakerTripped = "CIRCUIT_BREAKER_TRIPPED"
	// CodeNoStatute is raised when an action names a statute that does
	// not exist.
	CodeNoStatute = "NO_STATUTE_REGISTERED"
	// CodeUnauthorizedPolicyMutation is raised when a caller attempts to
	// mutate policy state outside the protected target realm.
	CodeUnauthorizedPolicyMutation = "UNAUTHORIZED_POLICY_MUTATION"
)

// defaultTargetRealm is the realm whose crossings are judged when the
// caller of a check does not name a realm itself.
const defaultTargetRealm = "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/treasury"

// ClauseRecord is one registered clause of a statute plus its bookkeeping.
type ClauseRecord struct {
	// Spec is the clause as the pure package evaluates it.
	Spec core.ClauseSpec
	// Title is the human readable clause title.
	Title string
	// Kind is the name of the clause kind as it was registered.
	Kind string
}

// WindowEntry is one allowed crossing inside the sliding window.
type WindowEntry struct {
	// Height is the block height of the crossing.
	Height int64
	// Amount is the size of the crossing.
	Amount int64
}

// Breaker is the circuit breaker of one statute.
type Breaker struct {
	// Tripped reports whether the breaker is open.
	Tripped bool
	// Reason explains why the breaker is open.
	Reason string
}

// Statute is the law that applies to one agent of one target realm.
type Statute struct {
	// Key identifies the statute: target realm and agent address.
	Key string
	// TargetRealm is the realm the statute governs.
	TargetRealm string
	// AgentAddr is the agent the statute governs.
	AgentAddr string
	// Clauses are the clauses of the statute, in registration order.
	Clauses []ClauseRecord
	// SourceHash is the SHA-256 of the Gno source the statute was
	// registered with.
	SourceHash string
	// Window holds the allowed crossings inside the sliding window.
	Window []WindowEntry
}

// Receipt is one recorded crossing.
//
// A receipt is the permanent record of a decision: it says what was asked
// for, who asked for it, how it ended and why.
type Receipt struct {
	// ID is the sequential receipt number.
	ID int64
	// TargetRealm is the realm the crossing was filed under.
	TargetRealm string
	// AgentAddr is the agent the crossing was filed under.
	AgentAddr string
	// FuncName is the function that was called.
	FuncName string
	// Recipient is the destination of the crossing.
	Recipient string
	// Amount is the size of the crossing in ugnot.
	Amount int64
	// Verdict is either "ALLOWED" or "HALTED".
	Verdict string
	// Clause is the id of the clause that decided the crossing.
	Clause string
	// Code is the stable refusal code, empty on allowance.
	Code string
	// Reason explains the verdict.
	Reason string
	// Height is the block height at which the receipt was written.
	Height int64
	// ArgsSummary is the caller supplied summary of the arguments.
	ArgsSummary string
}

var (
	// statutes holds the law per target realm and agent.
	statutes map[string]Statute
	// breakers holds the circuit breaker per statute key.
	breakers map[string]Breaker
	// receipts holds the crossing ledger, oldest first.
	receipts []Receipt
	// receiptSeq numbers the receipts.
	receiptSeq int64
	// checks counts every evaluation performed by this realm.
	checks int64
	// allowed counts the crossings that were permitted.
	allowed int64
	// halted counts the crossings that were refused.
	halted int64
	// heightOverride replaces the chain height when set. It exists so the
	// sliding window can be exercised deterministically in tests.
	heightOverride int64
	// heightOverrideSet reports whether heightOverride is in use.
	heightOverrideSet bool
)

// RegisterClause registers a clause in the statute of one agent.
//
// The statute is keyed by target realm and agent address, so one agent of
// one realm carries its own law. Registering the same clause id twice
// replaces the earlier clause, so a statute always holds one entry per id.
//
// The returned string is the statute key: it identifies the statute in
// ToggleClause, TripCircuitBreaker and ResetCircuitBreaker.
func RegisterClause(
	cur realm,
	targetRealm string,
	agentAddr address,
	id string,
	title string,
	kind string,
	maxAmount int64,
	windowBlocks int64,
	windowCap int64,
	minReserveBps int64,
	recipientsCSV string,
	blockedFuncsCSV string,
	requireDirect bool,
	gnoSource string,
) string {
	if !authorizedPolicyMutation(cur, targetRealm) {
		panic(core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":direct users cannot mutate policy state")
	}
	return registerClause(targetRealm, agentAddr, id, title, kind, maxAmount, windowBlocks, windowCap, minReserveBps, recipientsCSV, blockedFuncsCSV, requireDirect, gnoSource)
}

// registerClause is the unprotected implementation used by policy-controlled
// callers and deterministic unit tests. Exported mutation functions must
// always pass through the caller authentication above.
func registerClause(
	targetRealm string,
	agentAddr address,
	id string,
	title string,
	kind string,
	maxAmount int64,
	windowBlocks int64,
	windowCap int64,
	minReserveBps int64,
	recipientsCSV string,
	blockedFuncsCSV string,
	requireDirect bool,
	gnoSource string,
) string {
	if targetRealm == "" {
		panic("target realm must not be empty")
	}
	if id == "" {
		panic("clause id must not be empty")
	}
	kindID, ok := parseClauseKind(kind)
	if !ok {
		panic("unknown clause kind: " + kind)
	}
	spec := core.ClauseSpec{
		ID:                id,
		Title:             title,
		Kind:              kindID,
		MaxAmount:         maxAmount,
		WindowBlocks:      windowBlocks,
		WindowCap:         windowCap,
		MinReserveBps:     minReserveBps,
		AllowedRecipients: parseRecipients(recipientsCSV),
		BlockedFuncs:      parseList(blockedFuncsCSV),
		RequireDirect:     requireDirect,
		Active:            true,
	}
	if kindID == core.ClauseKindDirectUser {
		spec.RequireDirect = true
	}
	key := statuteKey(targetRealm, agentAddr.String())
	ensureStatutes()
	st := statutes[key]
	st.Key = key
	st.TargetRealm = targetRealm
	st.AgentAddr = agentAddr.String()
	st.SourceHash = hashSource(gnoSource)
	record := ClauseRecord{Spec: spec, Title: title, Kind: kind}
	replaced := false
	for i := range st.Clauses {
		if st.Clauses[i].Spec.ID == id {
			st.Clauses[i] = record
			replaced = true
			break
		}
	}
	if !replaced {
		st.Clauses = append(st.Clauses, record)
	}
	statutes[key] = st
	return key
}

// ToggleClause enables or disables a registered clause.
//
// A disabled clause stays in the statute but stops speaking: it produces no
// verdict at all, it does not quietly allow the crossing.
func ToggleClause(cur realm, statuteKey string, clauseID string, active bool) {
	st, ok := statutes[statuteKey]
	if !ok {
		panic("unknown statute: " + statuteKey)
	}
	if !authorizedPolicyMutation(cur, st.TargetRealm) {
		panic(core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":immediate caller does not match protected target realm")
	}
	toggleClause(st, statuteKey, clauseID, active)
}

// toggleClause is the unprotected deterministic implementation of a toggle.
func toggleClause(st Statute, statuteKey string, clauseID string, active bool) {
	found := false
	for i := range st.Clauses {
		if st.Clauses[i].Spec.ID == clauseID {
			st.Clauses[i].Spec.Active = active
			found = true
			break
		}
	}
	if !found {
		panic("unknown clause: " + clauseID)
	}
	statutes[statuteKey] = st
}

// TripCircuitBreaker opens the circuit breaker of one statute.
//
// While the breaker is open every crossing of that statute is refused with
// CIRCUIT_BREAKER_TRIPPED.
func TripCircuitBreaker(cur realm, statuteKey string, reason string) {
	st, ok := statutes[statuteKey]
	if !ok {
		panic("unknown statute: " + statuteKey)
	}
	if !authorizedPolicyMutation(cur, st.TargetRealm) {
		panic(core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":immediate caller does not match protected target realm")
	}
	tripCircuitBreaker(statuteKey, reason)
}

// tripCircuitBreaker is the unprotected deterministic implementation.
func tripCircuitBreaker(statuteKey string, reason string) {
	ensureBreakers()
	breaker := breakers[statuteKey]
	breaker.Tripped = true
	breaker.Reason = reason
	breakers[statuteKey] = breaker
}

// ResetCircuitBreaker closes the circuit breaker of one statute again.
func ResetCircuitBreaker(cur realm, statuteKey string, reason string) {
	st, ok := statutes[statuteKey]
	if !ok {
		panic("unknown statute: " + statuteKey)
	}
	if !authorizedPolicyMutation(cur, st.TargetRealm) {
		panic(core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":immediate caller does not match protected target realm")
	}
	resetCircuitBreaker(statuteKey, reason)
}

// resetCircuitBreaker is the unprotected deterministic implementation.
func resetCircuitBreaker(statuteKey string, reason string) {
	ensureBreakers()
	breaker := breakers[statuteKey]
	breaker.Tripped = false
	breaker.Reason = ""
	breakers[statuteKey] = breaker
}

// CheckAndRecord evaluates the statute of an agent and records the outcome.
//
// The statute that applies is the one of the calling realm and the given
// agent address. The function returns the verdict and the message of the
// verdict: on refusal the message is the canonical halt message
// LINTEL_HALT:<clause>:<code>:<reason>, on allowance it is the audit row of
// the crossing.
//
// A refusal is recorded as a HALTED receipt before the verdict is returned,
// so the ledger keeps a receipt for every crossing that did not happen.
//
// The public function keeps the historical panic-on-refusal contract. Code
// that needs a non-panicking realm boundary should use
// CheckAndRecordResult, which performs the same evaluation and returns the
// refusal instead of panicking.
func CheckAndRecord(
	cur realm,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	argsSummary string,
) (bool, string) {
	allowed, message := CheckAndRecordResult(
		cur,
		agentAddr,
		funcName,
		recipient,
		amount,
		vaultBalanceBefore,
		argsSummary,
	)
	if !allowed {
		panic(message)
	}
	return allowed, message
}

// CheckAndRecordResult evaluates the statute of an agent and records the
// outcome without panicking on a refusal.
//
// The immediate caller is derived from cur.Previous(). A direct user call
// cannot mutate receipts, counters or window state. A realm call is accepted
// only when the immediate caller realm is the statute's protected
// TargetRealm and the requested agent is the statute's registered AgentAddr.
// Authentication happens before every policy-state mutation.
//
// When no statute is registered, the result fails closed with CodeNoStatute
// and the canonical LINTEL_HALT message. It never allows by default.
func CheckAndRecordResult(
	cur realm,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	argsSummary string,
) (bool, string) {
	targetRealm := callerRealm(cur)
	key := statuteKey(targetRealm, agentAddr.String())
	st, exists := statutes[key]
	if !exists {
		reason := "no statute registered for agent"
		return false, core.HaltPrefix + "no-statute:" + CodeNoStatute + ":" + reason
	}
	if !authorizedPolicyCaller(cur, st, agentAddr) {
		reason := "immediate caller realm does not match protected target realm"
		return false, core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":" + reason
	}
	return checkAndRecord(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, argsSummary)
}

// RecordRefusal records a refusal that was decided elsewhere.
//
// It is used by protected realms that enforce the statute themselves, so the
// ledger keeps a receipt for every crossing that did not happen. The caller
// must be the statute's protected target realm and the agent must be
// registered. Unauthorized calls return a canonical rejection and never
// mutate receipts or counters.
func RecordRefusal(
	cur realm,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	clauseID string,
	reason string,
) string {
	if cur.Previous().IsUserCall() {
		return core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":direct users cannot mutate policy state"
	}
	targetRealm := callerRealm(cur)
	key := statuteKey(targetRealm, agentAddr.String())
	st, exists := statutes[key]
	if !exists {
		return core.HaltPrefix + "no-statute:" + CodeNoStatute + ":no statute registered for agent"
	}
	if !authorizedPolicyCaller(cur, st, agentAddr) {
		return core.HaltPrefix + "policy-authentication:" + CodeUnauthorizedPolicyMutation + ":immediate caller realm does not match protected target realm"
	}
	return recordRefusal(targetRealm, agentAddr, funcName, recipient, amount, clauseID, reason)
}

// SimulateCheck evaluates the statute of an agent without recording
// anything.
//
// It returns one audit row: the same row the crossing ledger would hold,
// built by the pure package from the verdict of the evaluation.
func SimulateCheck(
	cur realm,
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
) string {
	if targetRealm == "" {
		targetRealm = defaultTargetRealm
	}
	return simulateCheckWithSpend(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, -1)
}

// simulateCheckWithSpend evaluates a statute without mutating policy state.
// A negative windowSpent uses the statute's recorded sliding window; a
// non-negative value substitutes that explicit spend for window clauses.
func simulateCheckWithSpend(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	windowSpent int64,
) string {
	if targetRealm == "" {
		targetRealm = defaultTargetRealm
	}
	ctx := buildContext(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, "")
	key := statuteKey(targetRealm, agentAddr.String())
	st, exists := statutes[key]
	if !exists {
		verdict := core.Verdict{
			Allowed:  false,
			ClauseID: "no-statute",
			Code:     CodeNoStatute,
			Reason:   "no statute registered for agent",
		}
		return core.FormatAuditRow(verdict, ctx)
	}
	if breaker := breakers[key]; breaker.Tripped {
		verdict := core.Verdict{
			Allowed:  false,
			ClauseID: "circuit-breaker",
			Code:     CodeCircuitBreakerTripped,
			Reason:   breaker.Reason,
		}
		return core.FormatAuditRow(verdict, ctx)
	}
	remaining, verdict, refused := evaluateWithSpend(st, ctx, windowSpent)
	if refused {
		return core.FormatAuditRow(verdict, ctx)
	}
	verdict.Allowed = true
	verdict.Reason = "all active clauses allow the action"
	verdict.RemainingBudget = remaining
	return core.FormatAuditRow(verdict, ctx)
}

// SimulateCheckWithSpent evaluates a statute with an explicit amount already
// spent in its sliding window. It never records a receipt or mutates policy
// state.
func SimulateCheckWithSpent(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	windowSpent int64,
) string {
	return simulateCheckWithSpend(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, windowSpent)
}

// SimulateCandidateClause evaluates the canonical candidate-clause vector
// against an explicit window spend. It is read-only like SimulateCheck.
func SimulateCandidateClause(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	windowSpent int64,
) string {
	return simulateCheckWithSpend(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, windowSpent)
}

// GetStatuteJSON returns the statute of one agent as a JSON document.
//
// The document holds a "clauses" array; every entry carries the clause id,
// its title, its kind, whether it is active and the parameters it was
// registered with. The document also carries the source hash of the statute
// and the state of its circuit breaker.
func GetStatuteJSON(targetRealm string, agentAddr string) string {
	key := statuteKey(targetRealm, agentAddr)
	st, ok := statutes[key]
	breaker := breakers[key]
	var b strings.Builder
	b.WriteString(`{"targetRealm":`)
	b.WriteString(jsonString(targetRealm))
	b.WriteString(`,"agentAddr":`)
	b.WriteString(jsonString(agentAddr))
	b.WriteString(`,"statuteKey":`)
	b.WriteString(jsonString(key))
	b.WriteString(`,"sourceHash":`)
	if ok {
		b.WriteString(jsonString(st.SourceHash))
	} else {
		b.WriteString(`""`)
	}
	b.WriteString(`,"breakerTripped":`)
	b.WriteString(strconv.FormatBool(breaker.Tripped))
	b.WriteString(`,"breakerReason":`)
	b.WriteString(jsonString(breaker.Reason))
	b.WriteString(`,"clauses":[`)
	if ok {
		for i := range st.Clauses {
			if i > 0 {
				b.WriteString(",")
			}
			writeClauseJSON(&b, st.Clauses[i])
		}
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetReceiptsJSON returns the crossing ledger as a JSON document.
//
// The document holds a "receipts" array; every entry carries the receipt id,
// the realm and agent it was filed under, the function, the amount, the
// recipient, the verdict, the deciding clause, the refusal code, the reason
// and the block height. A limit of zero or less returns every receipt of
// the realm.
func GetReceiptsJSON(targetRealm string, limit int) string {
	var b strings.Builder
	b.WriteString(`{"receipts":[`)
	written := 0
	for i := range receipts {
		if targetRealm != "" && receipts[i].TargetRealm != targetRealm {
			continue
		}
		if limit > 0 && written >= limit {
			break
		}
		if written > 0 {
			b.WriteString(",")
		}
		writeReceiptJSON(&b, receipts[i])
		written++
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetStatsJSON returns the counters of the realm as a JSON document.
//
// The document carries the number of checks, how many were allowed, how many
// were halted, how many statutes exist, how many clauses exist, how many
// receipts exist and how many circuit breakers are open.
func GetStatsJSON() string {
	tripped := 0
	for _, breaker := range breakers {
		if breaker.Tripped {
			tripped++
		}
	}
	var b strings.Builder
	b.WriteString(`{"checks":`)
	b.WriteString(strconv.FormatInt(checks, 10))
	b.WriteString(`,"allowed":`)
	b.WriteString(strconv.FormatInt(allowed, 10))
	b.WriteString(`,"halted":`)
	b.WriteString(strconv.FormatInt(halted, 10))
	b.WriteString(`,"statutes":`)
	b.WriteString(strconv.Itoa(len(statutes)))
	b.WriteString(`,"clauses":`)
	b.WriteString(strconv.Itoa(clauseCount()))
	b.WriteString(`,"receipts":`)
	b.WriteString(strconv.Itoa(len(receipts)))
	b.WriteString(`,"breakersTripped":`)
	b.WriteString(strconv.Itoa(tripped))
	b.WriteString(`}`)
	return b.String()
}

// Render renders the realm for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Lintel statute\n\n")
	b.WriteString("The living statute of the Lintel customs house. Every crossing is\n")
	b.WriteString("evaluated against these clauses before it can happen.\n\n")
	b.WriteString("## Statutes\n\n")
	if len(statutes) == 0 {
		b.WriteString("_No statute is registered yet._\n")
	}
	for _, key := range statuteKeys() {
		st := statutes[key]
		b.WriteString("- **")
		b.WriteString(st.TargetRealm)
		b.WriteString("** / ")
		b.WriteString(st.AgentAddr)
		b.WriteString(" — ")
		b.WriteString(strconv.Itoa(len(st.Clauses)))
		b.WriteString(" clauses, source `")
		b.WriteString(st.SourceHash)
		b.WriteString("`")
		if breaker := breakers[key]; breaker.Tripped {
			b.WriteString(" — breaker **tripped**: ")
			b.WriteString(breaker.Reason)
		}
		b.WriteString("\n")
	}
	b.WriteString("\n## Counters\n\n")
	b.WriteString("- checks: ")
	b.WriteString(strconv.FormatInt(checks, 10))
	b.WriteString("\n- allowed: ")
	b.WriteString(strconv.FormatInt(allowed, 10))
	b.WriteString("\n- halted: ")
	b.WriteString(strconv.FormatInt(halted, 10))
	b.WriteString("\n\n## Recent receipts\n\n")
	if len(receipts) == 0 {
		b.WriteString("_No crossing has been recorded yet._\n")
	}
	start := 0
	if len(receipts) > 20 {
		start = len(receipts) - 20
	}
	for i := start; i < len(receipts); i++ {
		b.WriteString("- `")
		b.WriteString(strconv.FormatInt(receipts[i].ID, 10))
		b.WriteString("` ")
		b.WriteString(receipts[i].Verdict)
		b.WriteString(" ")
		b.WriteString(receipts[i].FuncName)
		b.WriteString(" ")
		b.WriteString(strconv.FormatInt(receipts[i].Amount, 10))
		b.WriteString("ugnot → ")
		b.WriteString(receipts[i].Recipient)
		if receipts[i].Clause != "" {
			b.WriteString(" (")
			b.WriteString(receipts[i].Clause)
			b.WriteString(")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// checkAndRecord evaluates the statute of one agent of one realm and records
// the outcome.
func checkAndRecord(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	argsSummary string,
) (bool, string) {
	checks++
	ctx := buildContext(targetRealm, agentAddr, funcName, recipient, amount, vaultBalanceBefore, argsSummary)
	key := statuteKey(targetRealm, agentAddr.String())
	st, exists := statutes[key]
	if !exists {
		// No statute means no rule: the crossing is permitted and the
		// receipt says why.
		verdict := core.Verdict{Allowed: true, Reason: "no statute registered for agent"}
		writeReceipt(targetRealm, agentAddr, funcName, recipient, amount, "ALLOWED", "", "", verdict.Reason, argsSummary)
		allowed++
		return true, core.FormatAuditRow(verdict, ctx)
	}
	if breaker := breakers[key]; breaker.Tripped {
		verdict := core.Verdict{
			Allowed:  false,
			ClauseID: "circuit-breaker",
			Code:     CodeCircuitBreakerTripped,
			Reason:   breaker.Reason,
		}
		writeReceipt(targetRealm, agentAddr, funcName, recipient, amount, "HALTED", verdict.ClauseID, verdict.Code, verdict.Reason, argsSummary)
		halted++
		return false, core.HaltPrefix + verdict.ClauseID + ":" + verdict.Code + ":" + verdict.Reason
	}
	remaining, verdict, refused := evaluate(st, ctx)
	if refused {
		writeReceipt(targetRealm, agentAddr, funcName, recipient, amount, "HALTED", verdict.ClauseID, verdict.Code, verdict.Reason, argsSummary)
		halted++
		return false, core.HaltPrefix + verdict.ClauseID + ":" + verdict.Code + ":" + verdict.Reason
	}
	verdict.Allowed = true
	verdict.Reason = "all active clauses allow the action"
	verdict.RemainingBudget = remaining
	st.Window = append(st.Window, WindowEntry{Height: ctx.BlockHeight, Amount: amount})
	statutes[key] = st
	writeReceipt(targetRealm, agentAddr, funcName, recipient, amount, "ALLOWED", "", "", verdict.Reason, argsSummary)
	allowed++
	return true, core.FormatAuditRow(verdict, ctx)
}

// recordRefusal records a refusal that was decided elsewhere.
func recordRefusal(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	clauseID string,
	reason string,
) string {
	checks++
	receipt := writeReceipt(targetRealm, agentAddr, funcName, recipient, amount, "HALTED", clauseID, "", reason, "")
	halted++
	return strconv.FormatInt(receipt.ID, 10)
}

// evaluate runs the clauses of a statute in registration order.
//
// Every clause is evaluated on its own so that each window clause is
// measured against its own sliding window. The first refusal wins, exactly
// like the pure package does for a list of clauses.
func evaluate(st Statute, ctx core.ActionContext) (int64, core.Verdict, bool) {
	return evaluateWithSpend(st, ctx, -1)
}

// evaluateWithSpend evaluates a statute using explicit window spend when it
// is non-negative, otherwise it uses the statute's recorded sliding window.
func evaluateWithSpend(st Statute, ctx core.ActionContext, explicitWindowSpent int64) (int64, core.Verdict, bool) {
	remaining := int64(0)
	hasWindow := false
	for i := range st.Clauses {
		spec := st.Clauses[i].Spec
		if !spec.Active {
			continue
		}
		spent := int64(0)
		if spec.Kind == core.ClauseKindWindowCap {
			if explicitWindowSpent >= 0 {
				spent = explicitWindowSpent
			} else {
				spent = windowSpend(st, spec.WindowBlocks, ctx.BlockHeight)
			}
		}
		verdict := core.EvaluateAll([]core.ClauseSpec{spec}, spent, ctx)
		if !verdict.Allowed {
			return remaining, verdict, true
		}
		if spec.Kind == core.ClauseKindWindowCap {
			if !hasWindow || verdict.RemainingBudget < remaining {
				remaining = verdict.RemainingBudget
				hasWindow = true
			}
		}
	}
	return remaining, core.Verdict{}, false
}

// windowSpend sums the allowed crossings inside the sliding window.
//
// A crossing belongs to the window when it happened less than windowBlocks
// blocks ago.
func windowSpend(st Statute, windowBlocks int64, height int64) int64 {
	if windowBlocks <= 0 {
		return 0
	}
	spent := int64(0)
	for i := range st.Window {
		if st.Window[i].Height > height-windowBlocks {
			spent += st.Window[i].Amount
		}
	}
	return spent
}

// buildContext fills the action context the pure package evaluates.
//
// The caller of the check is the agent whose statute applies; the origin
// caller is the account that signed the transaction. A statute that demands
// a direct user call therefore refuses a crossing that was relayed by
// another realm, and an origin lock refuses a crossing whose claimed agent
// is not the signer.
func buildContext(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	vaultBalanceBefore int64,
	argsSummary string,
) core.ActionContext {
	origin := unsafe.OriginCaller()
	if origin == "" {
		// Without a transaction origin the agent is its own origin: the
		// crossing cannot be attributed to somebody else.
		origin = agentAddr
	}
	args := []string{}
	if argsSummary != "" {
		args = append(args, argsSummary)
	}
	return core.ActionContext{
		RealmPath:          targetRealm,
		FuncName:           funcName,
		Caller:             agentAddr,
		OriginCaller:       origin,
		IsDirectUserCall:   origin == agentAddr,
		CoinsSent:          0,
		Recipient:          recipient,
		Amount:             amount,
		Args:               args,
		BlockHeight:        currentHeight(),
		VaultBalanceBefore: vaultBalanceBefore,
	}
}

// callerRealm is the realm that asked for the check: the statute of that
// realm and the agent applies.
func callerRealm(cur realm) string {
	path := cur.Previous().PkgPath()
	if path == "" {
		return defaultTargetRealm
	}
	return path
}

// authorizedPolicyMutation authenticates a policy mutation by comparing the
// immediate caller realm with the protected target realm. Direct user calls
// always fail closed.
func authorizedPolicyMutation(cur realm, targetRealm string) bool {
	previous := cur.Previous()
	if previous.IsUserCall() {
		return false
	}
	return targetRealm != "" && previous.PkgPath() == targetRealm
}

// authorizedPolicyCaller authenticates a policy mutation made across a
// realm boundary.
//
// Direct user calls are never allowed to mutate policy state or receipts.
// A realm call is accepted only when its immediate caller is the statute's
// protected TargetRealm and the requested agent is the statute's registered
// AgentAddr.
func authorizedPolicyCaller(cur realm, st Statute, requestedAgent address) bool {
	previous := cur.Previous()
	if previous.IsUserCall() {
		return false
	}
	return previous.PkgPath() == st.TargetRealm &&
		st.AgentAddr != "" && st.AgentAddr == requestedAgent.String()
}

// currentHeight is the block height the evaluation runs at.
func currentHeight() int64 {
	if heightOverrideSet {
		return heightOverride
	}
	return runtime.ChainHeight()
}

// writeReceipt appends a receipt to the ledger.
func writeReceipt(
	targetRealm string,
	agentAddr address,
	funcName string,
	recipient address,
	amount int64,
	verdict string,
	clause string,
	code string,
	reason string,
	argsSummary string,
) Receipt {
	receiptSeq++
	receipt := Receipt{
		ID:          receiptSeq,
		TargetRealm: targetRealm,
		AgentAddr:   agentAddr.String(),
		FuncName:    funcName,
		Recipient:   recipient.String(),
		Amount:      amount,
		Verdict:     verdict,
		Clause:      clause,
		Code:        code,
		Reason:      reason,
		Height:      currentHeight(),
		ArgsSummary: argsSummary,
	}
	receipts = append(receipts, receipt)
	return receipt
}

// statuteKey is the key of the statute of one agent of one realm.
func statuteKey(targetRealm string, agentAddr string) string {
	return targetRealm + "/" + agentAddr
}

// ensureStatutes prepares the statute map.
func ensureStatutes() {
	if statutes == nil {
		statutes = map[string]Statute{}
	}
}

// ensureBreakers prepares the breaker map.
func ensureBreakers() {
	if breakers == nil {
		breakers = map[string]Breaker{}
	}
}

// statuteKeys returns the keys of every statute, in a stable order.
func statuteKeys() []string {
	keys := make([]string, 0, len(statutes))
	for key := range statutes {
		keys = append(keys, key)
	}
	for i := 0; i < len(keys); i++ {
		for j := i + 1; j < len(keys); j++ {
			if keys[j] < keys[i] {
				keys[i], keys[j] = keys[j], keys[i]
			}
		}
	}
	return keys
}

// clauseCount counts every clause of every statute.
func clauseCount() int {
	count := 0
	for _, st := range statutes {
		count += len(st.Clauses)
	}
	return count
}

// hashSource is the SHA-256 of the Gno source a statute was registered with.
func hashSource(source string) string {
	sum := sha256.Sum256([]byte(source))
	return hex.EncodeToString(sum[:])
}

// parseClauseKind maps a registered clause kind name onto the pure
// package clause kind.
func parseClauseKind(kind string) (core.ClauseKind, bool) {
	switch normalizeName(kind) {
	case "amountlimit", "maxsingleoutflow", "maxamount":
		return core.ClauseKindAmountLimit, true
	case "recipientallowlist", "allowlist":
		return core.ClauseKindRecipientAllowlist, true
	case "originlock":
		return core.ClauseKindOriginLock, true
	case "functionlock", "functionblocklist", "blockedfunctions":
		return core.ClauseKindFunctionLock, true
	case "windowcap", "windowratecap":
		return core.ClauseKindWindowCap, true
	case "reservefloor":
		return core.ClauseKindReserveFloor, true
	case "directuser", "directusercall":
		return core.ClauseKindDirectUser, true
	}
	return core.ClauseKind(0), false
}

// normalizeName strips the punctuation and the case of a kind name.
func normalizeName(name string) string {
	var b strings.Builder
	for _, r := range name {
		if r >= 'A' && r <= 'Z' {
			b.WriteRune(r + ('a' - 'A'))
			continue
		}
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// parseRecipients reads a comma separated list of recipient addresses.
func parseRecipients(csv string) []address {
	list := []address{}
	for _, item := range parseList(csv) {
		list = append(list, address(item))
	}
	return list
}

// parseList reads a comma separated list of names.
func parseList(csv string) []string {
	list := []string{}
	for _, item := range strings.Split(csv, ",") {
		trimmed := strings.TrimSpace(item)
		if trimmed != "" {
			list = append(list, trimmed)
		}
	}
	return list
}

// writeClauseJSON writes one clause of a statute.
func writeClauseJSON(b *strings.Builder, clause ClauseRecord) {
	b.WriteString(`{"id":`)
	b.WriteString(jsonString(clause.Spec.ID))
	b.WriteString(`,"title":`)
	b.WriteString(jsonString(clause.Title))
	b.WriteString(`,"kind":`)
	b.WriteString(jsonString(clause.Kind))
	b.WriteString(`,"active":`)
	b.WriteString(strconv.FormatBool(clause.Spec.Active))
	b.WriteString(`,"requireDirect":`)
	b.WriteString(strconv.FormatBool(clause.Spec.RequireDirect))
	b.WriteString(`,"maxAmount":`)
	b.WriteString(strconv.FormatInt(clause.Spec.MaxAmount, 10))
	b.WriteString(`,"windowBlocks":`)
	b.WriteString(strconv.FormatInt(clause.Spec.WindowBlocks, 10))
	b.WriteString(`,"windowCap":`)
	b.WriteString(strconv.FormatInt(clause.Spec.WindowCap, 10))
	b.WriteString(`,"minReserveBps":`)
	b.WriteString(strconv.FormatInt(clause.Spec.MinReserveBps, 10))
	b.WriteString(`,"allowedRecipients":[`)
	for i := range clause.Spec.AllowedRecipients {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonString(clause.Spec.AllowedRecipients[i].String()))
	}
	b.WriteString(`],"blockedFuncs":[`)
	for i := range clause.Spec.BlockedFuncs {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonString(clause.Spec.BlockedFuncs[i]))
	}
	b.WriteString(`]}`)
}

// writeReceiptJSON writes one receipt of the ledger.
func writeReceiptJSON(b *strings.Builder, receipt Receipt) {
	b.WriteString(`{"id":`)
	b.WriteString(jsonString(strconv.FormatInt(receipt.ID, 10)))
	b.WriteString(`,"targetRealm":`)
	b.WriteString(jsonString(receipt.TargetRealm))
	b.WriteString(`,"agentAddr":`)
	b.WriteString(jsonString(receipt.AgentAddr))
	b.WriteString(`,"action":`)
	b.WriteString(jsonString(receipt.FuncName))
	b.WriteString(`,"amount":`)
	b.WriteString(jsonString(strconv.FormatInt(receipt.Amount, 10)))
	b.WriteString(`,"recipient":`)
	b.WriteString(jsonString(receipt.Recipient))
	b.WriteString(`,"verdict":`)
	b.WriteString(jsonString(receipt.Verdict))
	b.WriteString(`,"clause":`)
	b.WriteString(jsonString(receipt.Clause))
	b.WriteString(`,"code":`)
	b.WriteString(jsonString(receipt.Code))
	b.WriteString(`,"reason":`)
	b.WriteString(jsonString(receipt.Reason))
	b.WriteString(`,"height":`)
	b.WriteString(strconv.FormatInt(receipt.Height, 10))
	b.WriteString(`,"argsSummary":`)
	b.WriteString(jsonString(receipt.ArgsSummary))
	b.WriteString(`}`)
}

// jsonString renders a string as a JSON string literal.
func jsonString(text string) string {
	var b strings.Builder
	b.WriteString(`"`)
	for _, r := range text {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				const hex = "[REDACTED]abcdef"
				b.WriteByte(hex[(r>>4)&0xf])
				b.WriteByte(hex[r&0xf])
				continue
			}
			b.WriteRune(r)
		}
	}
	b.WriteString(`"`)
	return b.String()
}
