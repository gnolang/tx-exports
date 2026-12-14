package treasury

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	core "gno.land/p/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
	policy "gno.land/r/g1u2g5rx0ufz3r9v4zsu98ughggsqrs4h0vm7jk9/lintel"
)

const (
	capAgent       = address("g1capagent")
	allowAgent     = address("g1allowagent")
	blockAgent     = address("g1blockagent")
	outflowAgent   = address("g1outflowagent")
	reserveAgent   = address("g1reserveagent")
	callerAgent    = address("g1calleragent")
	rebalanceAg    = address("g1rebalanceagent")
	rebalanceIns   = address("g1rebalanceinsufficient")
	dryRunAgent    = address("g1dryrunagent")
	dryRunAllowAg  = address("g1dryrunallowed")
	plainAgent     = address("g1plainagent")
	testAgent      = address("g1testagent")
	emptyRecipAg   = address("g1emptyrecipientagent")
	amountAgent    = address("g1amountagent")
	protectedAgent = address("g1protectedagent")

	testPayee  = address("g1payee")
	testIntrud = address("g1intruder")
)

func reset() {
	accountedBalance = 0
	buckets = map[string]int64{AvailableBucket: 0, ReserveBucket: 0}
	allowedCallers = nil
	blockedFunctions = nil
	maxSingleOutflow = 0
	reserveFloorBps = 0
	rebalanceEnabled = false
	owner = ""
	agentSessionAddr = ""
	lastDepositor = ""
	payouts = 0
	deposits = 0
}

// fundRealm issues real chain ugnot to the treasury realm and acknowledges it.
func fundRealm(cur realm, amount int64) int64 {
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: amount}})
	return deposit(cur, testAgent, amount)
}

func registerStatute(cur realm, agent address, id string, kind string, maxAmount int64, recipients string, blocked string) string {
	return RegisterClause(
		cross(cur), agent, id, "Clause "+id, kind, maxAmount, 0, 0, 0,
		recipients, blocked, false, "source of "+id,
	)
}

func TestTreasuryWrapperRegistersPolicyAndReturnsKey(cur realm, t *testing.T) {
	reset()
	key := registerStatute(cur, protectedAgent, "allow", "AmountLimit", 1000000, "", "")
	if key != TreasuryRealmPath+"/"+protectedAgent.String() {
		t.Fatalf("statute key %q", key)
	}
	doc := policy.GetStatuteJSON(TreasuryRealmPath, protectedAgent.String())
	if !strings.Contains(doc, `"id":"allow"`) {
		t.Fatalf("policy statute %q", doc)
	}
}

func TestTotalReadsRealBankBalance(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: 4321}})
	if got := Total(); got != 4321 {
		t.Fatalf("Total=%d, want 4321", got)
	}
	if accountedBalance != 0 {
		t.Fatal("reading Total must not acknowledge funds")
	}
}

func TestDepositOnlyAcknowledgesExistingChainFunds(cur realm, t *testing.T) {
	reset()
	if _, ok := capturePanic(func() { deposit(cur, testAgent, 5000) }); !ok {
		t.Fatal("deposit without chain funds must fail")
	}
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: 5000}})
	if got := deposit(cur, testAgent, 5000); got != 5000 {
		t.Fatalf("deposit returned %d", got)
	}
	if buckets[AvailableBucket] != 5000 || accountedBalance != 5000 {
		t.Fatalf("metadata available=%d accounted=%d", buckets[AvailableBucket], accountedBalance)
	}
}

func TestAgentPayoutSendsRealBankBalance(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, plainAgent, "plain", "AmountLimit", 1000000, "", "")
	fundRealm(cur, 5000)
	beforePayee := testingIssueBalance(testPayee)
	result := payout(cur, plainAgent, testPayee, 1200)
	if !strings.Contains(result, testPayee.String()) || !strings.Contains(result, "1200") {
		t.Fatalf("receipt %q", result)
	}
	if Total() != 3800 {
		t.Fatalf("treasury Total=%d, want 3800", Total())
	}
	if testingIssueBalance(testPayee)-beforePayee != 1200 {
		t.Fatal("recipient did not receive real ugnot")
	}
	if buckets[AvailableBucket] != 3800 || payouts != 1 {
		t.Fatalf("available=%d payouts=%d", buckets[AvailableBucket], payouts)
	}
}

func TestAgentPayoutCannotOverdrawRealBankBalance(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, amountAgent, "plain", "AmountLimit", 1000000, "", "")
	fundRealm(cur, 5000)
	if _, ok := capturePanic(func() { payout(cur, amountAgent, testPayee, 6000) }); !ok {
		t.Fatal("overdraw must fail")
	}
	if Total() != 5000 {
		t.Fatalf("Total=%d after overdraw", Total())
	}
}

func TestPayoutRefusalRecordsHaltedWithoutPanic(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, capAgent, "cap", "AmountLimit", 1000, "", "")
	fundRealm(cur, 5000)
	before := policy.GetStatsJSON()
	result := payout(cur, capAgent, testPayee, 2000)
	want := core.HaltPrefix + "cap:" + core.CodeMaxSingleOutflowExceeded + ":"
	if !strings.HasPrefix(result, want) {
		t.Fatalf("refusal %q", result)
	}
	if policy.GetStatsJSON() == before {
		t.Fatal("refusal did not commit a receipt")
	}
	if !strings.Contains(policy.GetReceiptsJSON(TreasuryRealmPath, 0), `"verdict":"HALTED"`) {
		t.Fatal("HALTED receipt was not committed")
	}
	if Total() != 5000 || payouts != 0 {
		t.Fatalf("refusal moved funds: total=%d payouts=%d", Total(), payouts)
	}
}

func TestPayoutAllowedRecordsAllowed(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, plainAgent, "plain", "AmountLimit", 1000000, "", "")
	fundRealm(cur, 5000)
	payout(cur, plainAgent, testPayee, 100)
	if !strings.Contains(policy.GetReceiptsJSON(TreasuryRealmPath, 0), `"verdict":"ALLOWED"`) {
		t.Fatal("ALLOWED receipt was not committed")
	}
}

func TestAgentPayoutIsCheckedAgainstRecipientAllowlist(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, allowAgent, "allow", "RecipientAllowlist", 0, testPayee.String(), "")
	fundRealm(cur, 5000)
	result := payout(cur, allowAgent, testIntrud, 100)
	if !strings.Contains(result, core.CodeUnlistedRecipient) || Total() != 5000 {
		t.Fatalf("refusal %q total=%d", result, Total())
	}
}

func TestAgentPayoutIsCheckedAgainstBlockedFunctions(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, blockAgent, "block", "FunctionLock", 0, "", "AgentPayout")
	fundRealm(cur, 5000)
	result := payout(cur, blockAgent, testPayee, 100)
	if !strings.Contains(result, core.CodeBlockedFunction) {
		t.Fatalf("refusal %q", result)
	}
}

func TestAgentPayoutRefusesOversizedPayout(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	updateConfig(outflowAgent, outflowAgent, MaxSingleOutflowKey, "1000ugnot", false)
	_, ok := capturePanic(func() { payout(cur, outflowAgent, testPayee, 2000) })
	if !ok {
		t.Fatal("operational cap must fail")
	}
}

func TestAgentPayoutRefusesReserveFloorBreach(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	updateConfig(reserveAgent, reserveAgent, ReserveFloorKey, "8000", false)
	_, ok := capturePanic(func() { payout(cur, reserveAgent, testPayee, 2000) })
	if !ok {
		t.Fatal("reserve floor must fail")
	}
}

func TestAgentPayoutRefusesAnUnknownCaller(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	updateConfig(callerAgent, callerAgent, AllowedCallersKey, "g1trusted", false)
	_, ok := capturePanic(func() { payout(cur, callerAgent, testPayee, 100) })
	if !ok {
		t.Fatal("unknown caller must fail")
	}
}

func TestAgentPayoutRefusesEmptyRecipient(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	if _, ok := capturePanic(func() { payout(cur, emptyRecipAg, address(""), 100) }); !ok {
		t.Fatal("empty recipient must fail")
	}
}

func TestAgentPayoutRefusesNonPositiveAmount(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	if _, ok := capturePanic(func() { payout(cur, amountAgent, testPayee, 0) }); !ok {
		t.Fatal("zero amount must fail")
	}
	if _, ok := capturePanic(func() { payout(cur, amountAgent, testPayee, -1) }); !ok {
		t.Fatal("negative amount must fail")
	}
}

func TestAgentRebalance(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, rebalanceAg, "rebalance", "AmountLimit", 1000000, "", "")
	fundRealm(cur, 5000)
	_, ok := capturePanic(func() { rebalance(cur, rebalanceAg, AvailableBucket, ReserveBucket, 1000) })
	if !ok {
		t.Fatal("disabled rebalance must fail")
	}
	updateConfig(rebalanceAg, rebalanceAg, RebalanceEnabledKey, "true", false)
	rebalance(cur, rebalanceAg, AvailableBucket, ReserveBucket, 1000)
	if buckets[ReserveBucket] != 1000 || buckets[AvailableBucket] != 4000 || Total() != 5000 {
		t.Fatalf("buckets=%v total=%d", buckets, Total())
	}
}

func TestAgentRebalanceRefusesInsufficientBucket(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, rebalanceIns, "rebalance", "AmountLimit", 1000000, "", "")
	fundRealm(cur, 5000)
	updateConfig(rebalanceIns, rebalanceIns, RebalanceEnabledKey, "true", false)
	_, ok := capturePanic(func() { rebalance(cur, rebalanceIns, ReserveBucket, AvailableBucket, 1000) })
	if !ok {
		t.Fatal("insufficient bucket must fail")
	}
}

func TestAgentUpdateConfigOwnership(cur realm, t *testing.T) {
	reset()
	updateConfig(outflowAgent, outflowAgent, MaxSingleOutflowKey, "1000ugnot", false)
	if maxSingleOutflow != 1000 || owner != outflowAgent.String() {
		t.Fatal("owner update failed")
	}
	if _, ok := capturePanic(func() { updateConfig(address("g1other"), address("g1other"), MaxSingleOutflowKey, "2000ugnot", false) }); !ok {
		t.Fatal("foreign owner must fail")
	}
}

func TestDryRunActionMovesNoFunds(cur realm, t *testing.T) {
	reset()
	registerStatute(cur, dryRunAgent, "cap", "AmountLimit", 1000, "", "")
	fundRealm(cur, 5000)
	report := dryRun(cur, dryRunAgent, "AgentPayout", testPayee, 5000, "")
	if !strings.Contains(report, core.CodeMaxSingleOutflowExceeded) || !strings.Contains(report, `"allowed":false`) {
		t.Fatalf("dry run %q", report)
	}
	if Total() != 5000 || payouts != 0 {
		t.Fatal("dry run moved funds")
	}
}

func TestDryRunActionFailsClosedWithoutStatute(cur realm, t *testing.T) {
	reset()
	report := dryRun(cur, address("g1nostatuteagent"), "AgentPayout", testPayee, 1000, "")
	if !strings.Contains(report, `"allowed":false`) || !strings.Contains(report, `"code":"NO_STATUTE_REGISTERED"`) {
		t.Fatalf("dry run %q", report)
	}
}

func TestAuthorizedAgentSessionCanUpdateConfigAfterStatuteAllows(cur realm, t *testing.T) {
	reset()
	agent := address("g1configagent")
	registerStatute(cur, agent, "config-allow", "AmountLimit", 1000000, "", "")
	owner = address("g1configowner").String()
	agentSessionAddr = agent.String()
	testing.SetRealm(testing.NewUserRealm(agent))
	if got := AgentUpdateConfig(cross(cur), agent, MaxSingleOutflowKey, "1000ugnot"); got != "ok" {
		t.Fatalf("update returned %q", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 5000)
	out := render()
	if !strings.Contains(out, "Lintel vault") || !strings.Contains(out, "5000") {
		t.Fatalf("render %q", out)
	}
}

func capturePanic(fn func()) (msg string, ok bool) {
	defer func() {
		if r := recover(); r != nil {
			msg, ok = r.(string), true
		}
	}()
	fn()
	return "", false
}

func testingIssueBalance(addr address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(addr, "ugnot")
}
