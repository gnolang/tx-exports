package lintel

import (
	"strings"
	"testing"

	core "gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
)

const (
	testRealm = "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
	testAgent = address("g1testagent")
	testOther = address("g1otheragent")
)

func resetRealm() {
	statutes = nil
	breakers = nil
	receipts = nil
	receiptSeq = 0
	checks = 0
	allowed = 0
	halted = 0
	heightOverride = 100
	heightOverrideSet = true
}

// register is the deterministic internal helper. Exported RegisterClause is
// covered separately for caller authentication.
func register(cur realm, targetRealm string, agent address, id string, kind string) string {
	return registerClause(targetRealm, agent, id, "Clause "+id, kind, 1000000, 0, 0, 0, "", "", false, "source of "+id)
}

func TestDirectUserCannotMutatePolicy(cur realm, t *testing.T) {
	resetRealm()
	testing.SetRealm(testing.NewUserRealm(testAgent))
	before := GetStatsJSON()
	if authorizedPolicyMutation(cross(cur), testRealm) {
		t.Fatal("direct user registration must be rejected")
	}
	if GetStatsJSON() != before {
		t.Fatal("direct user registration mutated policy state")
	}
}

func TestProtectedRealmCanRegisterClause(cur realm, t *testing.T) {
	resetRealm()
	testing.SetRealm(testing.NewCodeRealm(testRealm))
	if !authorizedPolicyMutation(cross(cur), testRealm) {
		t.Fatal("protected realm registration must be accepted")
	}
	key := RegisterClause(cross(cur), testRealm, testAgent, "cap", "Cap", "AmountLimit", 1000, 0, 0, 0, "", "", false, "src")
	if key != testRealm+"/"+testAgent.String() {
		t.Fatalf("statute key %q", key)
	}
	if len(statutes[key].Clauses) != 1 {
		t.Fatal("protected registration did not create the clause")
	}
}

func TestRegisterClauseCreatesStatuteAndReturnsKey(cur realm, t *testing.T) {
	resetRealm()
	key := register(cur, testRealm, testAgent, "cap", "AmountLimit")
	if key != testRealm+"/"+testAgent.String() {
		t.Fatalf("statute key %q is not realm/agent", key)
	}
	st := statutes[key]
	if len(st.Clauses) != 1 || st.Clauses[0].Spec.ID != "cap" || !st.Clauses[0].Spec.Active {
		t.Fatalf("statute %+v", st)
	}
	if st.SourceHash != hashSource("source of cap") {
		t.Fatalf("source hash %q", st.SourceHash)
	}
}

func TestRegisterClauseReplacesTheSameID(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	registerClause(testRealm, testAgent, "cap", "New title", "RecipientAllowlist", 0, 0, 0, 0, "g1payee", "", false, "new source")
	st := statutes[testRealm+"/"+testAgent.String()]
	if len(st.Clauses) != 1 || st.Clauses[0].Spec.Kind != core.ClauseKindRecipientAllowlist {
		t.Fatalf("statute %+v", st)
	}
	if st.SourceHash != hashSource("new source") {
		t.Fatal("the source hash was not updated")
	}
}

func TestRegisterClauseKeepsStatutesOfAgentsApart(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	register(cur, testRealm, testOther, "cap", "AmountLimit")
	if len(statutes) != 2 {
		t.Fatalf("the realm holds %d statutes, want 2", len(statutes))
	}
}

func TestRegisterClauseRejectsBadInput(cur realm, t *testing.T) {
	resetRealm()
	if _, ok := capturePanic(func() { registerClause("", testAgent, "cap", "", "AmountLimit", 0, 0, 0, 0, "", "", false, "src") }); !ok {
		t.Fatal("expected a panic for an empty target realm")
	}
	if _, ok := capturePanic(func() { registerClause(testRealm, testAgent, "", "", "AmountLimit", 0, 0, 0, 0, "", "", false, "src") }); !ok {
		t.Fatal("expected a panic for an empty clause id")
	}
	if _, ok := capturePanic(func() {
		registerClause(testRealm, testAgent, "cap", "", "NoSuchKind", 0, 0, 0, 0, "", "", false, "src")
	}); !ok {
		t.Fatal("expected a panic for an unknown clause kind")
	}
}

func TestRegisterClauseParsesTheParameters(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "allow", "Allowlist", "RecipientAllowlist", 0, 0, 0, 0, "g1payee, g1other", "", false, "src")
	registerClause(testRealm, testAgent, "block", "Blocked", "FunctionLock", 0, 0, 0, 0, "", "AgentPayout, AgentRebalance", false, "src")
	registerClause(testRealm, testAgent, "window", "Window", "WindowCap", 0, 50, 1000, 0, "", "", false, "src")
	registerClause(testRealm, testAgent, "reserve", "Reserve", "ReserveFloor", 0, 0, 0, 2000, "", "", false, "src")
	st := statutes[testRealm+"/"+testAgent.String()]
	if len(st.Clauses[0].Spec.AllowedRecipients) != 2 || len(st.Clauses[1].Spec.BlockedFuncs) != 2 {
		t.Fatalf("parsed clauses %+v", st.Clauses)
	}
	if st.Clauses[2].Spec.WindowBlocks != 50 || st.Clauses[2].Spec.WindowCap != 1000 || st.Clauses[3].Spec.MinReserveBps != 2000 {
		t.Fatalf("parsed clauses %+v", st.Clauses)
	}
}

func TestToggleClause(cur realm, t *testing.T) {
	resetRealm()
	key := register(cur, testRealm, testAgent, "cap", "AmountLimit")
	st := statutes[key]
	toggleClause(st, key, "cap", false)
	if statutes[key].Clauses[0].Spec.Active {
		t.Fatal("the clause was not disabled")
	}
	st = statutes[key]
	toggleClause(st, key, "cap", true)
	if !statutes[key].Clauses[0].Spec.Active {
		t.Fatal("the clause was not enabled again")
	}
}

func TestCheckAndRecordAllowsAndRecords(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 400, 1000, "args")
	if !ok || allowed != 1 || checks != 1 {
		t.Fatalf("allowance=%v counters: allowed=%d checks=%d message=%s", ok, allowed, checks, message)
	}
	if len(receipts) != 1 || receipts[0].Verdict != "ALLOWED" || !strings.Contains(message, "result=ALLOWED") {
		t.Fatalf("receipts %+v message %q", receipts, message)
	}
}

func TestCheckAndRecordRefusesWithCanonicalMessage(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "cap", "Cap", "AmountLimit", 500, 0, 0, 0, "", "", false, "src")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 600, 1000, "")
	want := core.HaltPrefix + "cap:" + core.CodeMaxSingleOutflowExceeded + ":"
	if ok || !strings.HasPrefix(message, want) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
	if len(receipts) != 1 || receipts[0].Verdict != "HALTED" || receipts[0].Clause != "cap" {
		t.Fatalf("the refusal was not recorded: %+v", receipts)
	}
}

func TestCheckAndRecordRefusesUnlistedRecipient(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "allow", "Allowlist", "RecipientAllowlist", 0, 0, 0, 0, "g1payee", "", false, "src")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1intruder"), 10, 1000, "")
	if ok || !strings.Contains(message, core.CodeUnlistedRecipient) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
}

func TestCheckAndRecordRefusesBlockedFunction(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "block", "Blocked", "FunctionLock", 0, 0, 0, 0, "", "AgentRebalance", false, "src")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentRebalance", address(""), 10, 1000, "")
	if ok || !strings.Contains(message, core.CodeBlockedFunction) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
}

func TestCheckAndRecordRefusesReserveFloorBreach(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "reserve", "Reserve", "ReserveFloor", 0, 0, 0, 2000, "", "", false, "src")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 801, 1000, "")
	if ok || !strings.Contains(message, core.CodeReserveFloorBreach) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
}

func TestCheckAndRecordEnforcesTheSlidingBlockWindow(cur realm, t *testing.T) {
	resetRealm()
	registerClause(testRealm, testAgent, "window", "Window", "WindowCap", 0, 10, 1000, 0, "", "", false, "src")
	if ok, _ := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 600, 1000, ""); !ok {
		t.Fatal("the first crossing was refused")
	}
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 500, 1000, "")
	if ok || !strings.Contains(message, core.CodeWindowCapExceeded) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
	heightOverride = 111
	if ok, _ := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 900, 1000, ""); !ok {
		t.Fatal("the crossing was refused after the window moved on")
	}
}

func TestSimulateCheckWithSpentUsesExplicitWindowSpend(cur realm, t *testing.T) {
	resetRealm()
	agent := address("g1windowagent")
	registerClause(testRealm, agent, "window-cap", "Window cap", "WindowCap", 1000000, 100, 1000000, 0, "", "", false, "source")
	before := GetStatsJSON()
	row := SimulateCheckWithSpent(testRealm, agent, "AgentPayout", address("g1payee"), 400000, 1000000, 800000)
	if !strings.Contains(row, "result=HALTED") || !strings.Contains(row, "code="+core.CodeWindowCapExceeded) {
		t.Fatalf("explicit window spend did not halt: %q", row)
	}
	if GetStatsJSON() != before {
		t.Fatal("the read-only simulation mutated policy state")
	}
}

func TestSimulateCandidateClauseFailsClosedWithoutStatute(cur realm, t *testing.T) {
	resetRealm()
	row := SimulateCandidateClause(testRealm, address("g1missing"), "AgentPayout", address("g1payee"), 400000, 1000000, 800000)
	if !strings.Contains(row, "result=HALTED") || !strings.Contains(row, "code="+CodeNoStatute) {
		t.Fatalf("candidate simulation did not fail closed: %q", row)
	}
}

func TestCheckAndRecordResultFailsClosedWhenNoStatuteExists(cur realm, t *testing.T) {
	resetRealm()
	ok, message := CheckAndRecordResult(cur, testAgent, "AgentPayout", address("g1payee"), 10, 1000, "")
	want := core.HaltPrefix + "no-statute:" + CodeNoStatute + ":"
	if ok || !strings.HasPrefix(message, want) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
	if len(receipts) != 0 || checks != 0 || allowed != 0 || halted != 0 {
		t.Fatal("the failed-closed check mutated policy state")
	}
}

func TestCircuitBreakerRefusesEveryCrossing(cur realm, t *testing.T) {
	resetRealm()
	key := register(cur, testRealm, testAgent, "cap", "AmountLimit")
	tripCircuitBreaker(key, "manual stop")
	ok, message := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 10, 1000, "")
	want := core.HaltPrefix + "circuit-breaker:" + CodeCircuitBreakerTripped + ":"
	if ok || !strings.HasPrefix(message, want) {
		t.Fatalf("refusal=%v message=%q", ok, message)
	}
	if len(receipts) != 1 || receipts[0].Verdict != "HALTED" {
		t.Fatalf("the refusal was not recorded: %+v", receipts)
	}
	resetCircuitBreaker(key, "manual start")
	if ok, _ := checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 10, 1000, ""); !ok {
		t.Fatal("the crossing was refused after the breaker was reset")
	}
}

func TestRecordRefusalRejectsDirectUserMutation(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	before := GetStatsJSON()
	testing.SetRealm(testing.NewUserRealm(testAgent))
	result := RecordRefusal(cross(cur), testAgent, "AgentPayout", address("g1payee"), 900, "cap", "forged refusal")
	if !strings.Contains(result, CodeUnauthorizedPolicyMutation) || GetStatsJSON() != before {
		t.Fatalf("direct-user refusal was not rejected cleanly: %q", result)
	}
}

func TestRecordRefusalDoesNotPanic(cur realm, t *testing.T) {
	resetRealm()
	id := recordRefusal(testRealm, testAgent, "AgentPayout", address("g1bad"), 900, "cap", "manual refusal")
	if id != "1" || len(receipts) != 1 || receipts[0].Verdict != "HALTED" || halted != 1 || checks != 1 {
		t.Fatalf("receipt=%q receipts=%+v counters", id, receipts)
	}
}

func TestGetStatuteJSON(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	doc := GetStatuteJSON(testRealm, testAgent.String())
	for _, field := range []string{`"id":"cap"`, `"kind":"AmountLimit"`, `"active":true`, `"sourceHash":"`} {
		if !strings.Contains(doc, field) {
			t.Fatalf("statute JSON %q is missing %q", doc, field)
		}
	}
}

func TestGetReceiptsJSONHonoursTheLimit(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 10, 1000, "")
	checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 20, 1000, "")
	if strings.Count(GetReceiptsJSON(testRealm, 1), `"verdict"`) != 1 || strings.Count(GetReceiptsJSON(testRealm, 0), `"verdict"`) != 2 {
		t.Fatal("receipt limit was not honoured")
	}
}

func TestGetStatsJSON(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 10, 1000, "")
	doc := GetStatsJSON()
	for _, field := range []string{`"checks":1`, `"allowed":1`, `"halted":0`, `"statutes":1`, `"clauses":1`, `"receipts":1`} {
		if !strings.Contains(doc, field) {
			t.Fatalf("stats JSON %q is missing %q", doc, field)
		}
	}
}

func TestRenderIncludesTheStatuteAndTheReceipts(cur realm, t *testing.T) {
	resetRealm()
	register(cur, testRealm, testAgent, "cap", "AmountLimit")
	checkAndRecord(testRealm, testAgent, "AgentPayout", address("g1payee"), 10, 1000, "")
	out := Render("")
	if !strings.Contains(out, "Lintel statute") || !strings.Contains(out, testAgent.String()) || !strings.Contains(out, "AgentPayout") {
		t.Fatalf("the render does not show the statute and receipts: %q", out)
	}
}

func capturePanic(fn func()) (msg string, ok bool) {
	defer func() {
		if recovered := recover(); recovered != nil {
			msg, ok = recovered.(string), true
		}
	}()
	fn()
	return "", false
}
