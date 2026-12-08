package ochyro

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-ochyro001/policy"
)

func resetState() {
	vaults = avl.NewTree()
	nextVaultSeq = 0
	nextPendingSeq = 0
	nextEventSeq = 0
	totalProtected = 0
	totalExecuted = 0
	totalBlocked = 0
}

func assertAbortsContains(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, but function did not panic", substr)
	}
	msg, ok := r.(string)
	if !ok {
		t.Fatalf("expected string panic containing %q, got non-string panic: %v", substr, r)
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

func fundRealmForDeposit(amount int64) {
	pkgAddr := chain.PackageAddress("gno.land/r/nym-ochyro001/ochyro")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func TestVaultLifecycleAndOwnerGuards(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner1")
	stranger := testutils.TestAddress("stranger1")

	// Owner creates vault with 5 GNOT initial deposit.
	testing.SetRealm(testing.NewUserRealm(owner))
	fundRealmForDeposit(5000000)
	vid := CreateVault(cross(cur), "Main AI Treasury")
	uassert.Equal(t, "v1", vid)

	// Stranger deposits 1 GNOT (allowed to fund vault).
	testing.SetRealm(testing.NewUserRealm(stranger))
	fundRealmForDeposit(1000000)
	Deposit(cross(cur), vid)

	v := mustGetVault(vid)
	uassert.Equal(t, int64(6000000), v.Balance)

	// Stranger cannot withdraw, freeze, or grant keys.
	testing.SetOriginSend(nil)
	assertAbortsContains(t, "unauthorized", func() {
		Withdraw(cross(cur), vid, 100000)
	})
	assertAbortsContains(t, "unauthorized", func() {
		FreezeVault(cross(cur), vid)
	})

	// Owner withdraws 2 GNOT safely.
	testing.SetRealm(testing.NewUserRealm(owner))
	beforeOwner := banker.NewReadonlyBanker().GetCoin(owner, "ugnot")
	Withdraw(cross(cur), vid, 2000000)
	afterOwner := banker.NewReadonlyBanker().GetCoin(owner, "ugnot")

	uassert.Equal(t, int64(4000000), v.Balance)
	uassert.Equal(t, beforeOwner+2000000, afterOwner)
}

func TestAgentInstantSpendAndRealTransfer(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner2")
	agent := testutils.TestAddress("agent2")
	x402Seller := testutils.TestAddress("x402seller")

	testing.SetRealm(testing.NewUserRealm(owner))
	fundRealmForDeposit(5000000)
	vid := CreateVault(cross(cur), "x402 Agent Vault")
	testing.SetOriginSend(nil)

	// Grant scoped agent session key: max 0.5 GNOT/tx, 0.2 GNOT instant, 1.0 GNOT/100 blocks, cooldown 5.
	GrantSessionKey(
		cross(cur),
		vid,
		agent,
		"Claude x402 Bot",
		500000,
		200000,
		1000000,
		100,
		5,
		runtime.ChainHeight()+500,
		true,
		false,
		string(x402Seller),
	)

	// Agent executes legitimate 0.1 GNOT x402 payment.
	testing.SetRealm(testing.NewUserRealm(agent))
	beforeSeller := banker.NewReadonlyBanker().GetCoin(x402Seller, "ugnot")
	res := Spend(cross(cur), vid, x402Seller, 100000, "x402:/weather")
	afterSeller := banker.NewReadonlyBanker().GetCoin(x402Seller, "ugnot")

	uassert.True(t, strings.HasPrefix(res, "OK:"), "expected OK receipt, got "+res)
	uassert.Equal(t, beforeSeller+100000, afterSeller)
	uassert.Equal(t, int64(4900000), mustGetVault(vid).Balance)
	uassert.Equal(t, int64(1), mustGetVault(vid).ExecutedCount)
}

func TestTwoTierCoSignApproveAndVeto(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner3")
	agent := testutils.TestAddress("agent3")
	vendor := testutils.TestAddress("vendor3")

	testing.SetRealm(testing.NewUserRealm(owner))
	fundRealmForDeposit(2000000)
	vid := CreateVault(cross(cur), "Co-Sign Vault")
	testing.SetOriginSend(nil)

	GrantSessionKey(cross(cur), vid, agent, "Agent3", 500000, 200000, 1000000, 100, 0, 0, true, false, string(vendor))

	// Agent requests 0.35 GNOT (> 0.2 InstantCap, <= 0.5 MaxPerTx) -> queued for owner co-sign!
	testing.SetRealm(testing.NewUserRealm(agent))
	beforeVendor := banker.NewReadonlyBanker().GetCoin(vendor, "ugnot")
	res := Spend(cross(cur), vid, vendor, 350000, "larger dataset purchase")
	uassert.Equal(t, "PENDING:p1", res)
	uassert.Equal(t, beforeVendor, banker.NewReadonlyBanker().GetCoin(vendor, "ugnot"))
	uassert.Equal(t, int64(350000), mustGetVault(vid).Reserved)
	uassert.Equal(t, int64(1650000), mustGetVault(vid).AvailableBalance())

	// Owner cannot withdraw reserved funds.
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAbortsContains(t, "insufficient available", func() {
		Withdraw(cross(cur), vid, 1700000)
	})

	// Owner approves p1 -> coins transfer to vendor!
	appRes := ApprovePending(cross(cur), vid, "p1")
	uassert.True(t, strings.HasPrefix(appRes, "APPROVED:"), "expected APPROVED prefix")
	uassert.Equal(t, beforeVendor+350000, banker.NewReadonlyBanker().GetCoin(vendor, "ugnot"))
	uassert.Equal(t, int64(0), mustGetVault(vid).Reserved)
	uassert.Equal(t, int64(1650000), mustGetVault(vid).Balance)

	// Agent queues a second medium spend p2 -> Owner vetoes it!
	testing.SetRealm(testing.NewUserRealm(agent))
	res2 := Spend(cross(cur), vid, vendor, 300000, "suspicious request")
	uassert.Equal(t, "PENDING:p2", res2)
	uassert.Equal(t, int64(300000), mustGetVault(vid).Reserved)

	testing.SetRealm(testing.NewUserRealm(owner))
	VetoPending(cross(cur), vid, "p2")
	uassert.Equal(t, int64(0), mustGetVault(vid).Reserved)
	uassert.Equal(t, int64(1650000), mustGetVault(vid).Balance)
	uassert.Equal(t, int64(1), mustGetVault(vid).BlockedCount)
}

func TestCompromisedAgentAttacksBlockedOnChain(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner4")
	agent := testutils.TestAddress("agent4")
	seller := testutils.TestAddress("seller4")
	attacker := testutils.TestAddress("attacker4")

	testing.SetRealm(testing.NewUserRealm(owner))
	fundRealmForDeposit(5000000)
	vid := CreateVault(cross(cur), "Attack Test Vault")
	testing.SetOriginSend(nil)

	expHeight := runtime.ChainHeight() + 50
	GrantSessionKey(cross(cur), vid, agent, "Bot4", 500000, 0, 1000000, 100, 5, expHeight, true, false, string(seller))

	// 1. Unregistered attacker address blocked.
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertAbortsContains(t, "ERR_UNAUTHORIZED", func() {
		Spend(cross(cur), vid, attacker, 100000, "direct theft")
	})

	// 2. Prompt-injected agent tries to send 4 GNOT to attacker -> ERR_RECIPIENT_DENIED.
	testing.SetRealm(testing.NewUserRealm(agent))
	assertAbortsContains(t, policy.CodeRecipientDenied, func() {
		Spend(cross(cur), vid, attacker, 4000000, "prompt injection drain")
	})

	// 3. Over per-tx cap to approved seller -> ERR_TX_CAP.
	assertAbortsContains(t, policy.CodeTxCapExceeded, func() {
		Spend(cross(cur), vid, seller, 500001, "over cap")
	})

	// 4. Valid spend followed immediately by second spend -> ERR_COOLDOWN.
	Spend(cross(cur), vid, seller, 100000, "valid #1")
	assertAbortsContains(t, policy.CodeCooldown, func() {
		Spend(cross(cur), vid, seller, 100000, "rapid fire #2")
	})

	// 5. Vault freeze blocks everything even after cooldown passes.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(owner))
	FreezeVault(cross(cur), vid)

	testing.SetRealm(testing.NewUserRealm(agent))
	assertAbortsContains(t, policy.CodeVaultFrozen, func() {
		Spend(cross(cur), vid, seller, 100000, "while frozen")
	})

	// 6. Unfreeze then Panic Revoke -> permanently dead, cannot be resurrected!
	testing.SetRealm(testing.NewUserRealm(owner))
	UnfreezeVault(cross(cur), vid)
	RevokeSessionKey(cross(cur), vid, agent)

	testing.SetRealm(testing.NewUserRealm(agent))
	assertAbortsContains(t, policy.CodeKeyRevoked, func() {
		Spend(cross(cur), vid, seller, 100000, "after panic revoke")
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	assertAbortsContains(t, "cannot be resurrected", func() {
		GrantSessionKey(cross(cur), vid, agent, "Revive", 500000, 0, 1000000, 100, 0, 0, true, false, string(seller))
	})

	// 7. Native-session-only key rejects non-native EOA call.
	nativeAgent := testutils.TestAddress("native5")
	GrantSessionKey(cross(cur), vid, nativeAgent, "NativeOnly", 500000, 0, 1000000, 100, 0, 0, true, true, string(seller))
	testing.SetRealm(testing.NewUserRealm(nativeAgent))
	assertAbortsContains(t, policy.CodeNativeSessionRequired, func() {
		Spend(cross(cur), vid, seller, 100000, "missing native session")
	})

	// 8. Expiry test: skip past expHeight on a fresh key.
	expAgent := testutils.TestAddress("exp6")
	testing.SetRealm(testing.NewUserRealm(owner))
	GrantSessionKey(cross(cur), vid, expAgent, "ExpiringBot", 500000, 0, 1000000, 100, 0, runtime.ChainHeight()+3, true, false, string(seller))
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(expAgent))
	assertAbortsContains(t, policy.CodeExpired, func() {
		Spend(cross(cur), vid, seller, 100000, "after expiry")
	})
}

func TestSimulateRecordAndRenderRoutes(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner5")
	agent := testutils.TestAddress("agent5")
	seller := testutils.TestAddress("seller5")
	attacker := testutils.TestAddress("attacker5")

	testing.SetRealm(testing.NewUserRealm(owner))
	fundRealmForDeposit(5000000)
	vid := CreateVault(cross(cur), "Demo Vault")
	testing.SetOriginSend(nil)

	GrantSessionKey(cross(cur), vid, agent, "DemoBot", 500000, 200000, 1000000, 100, 0, 0, true, false, string(seller))

	// Gas-free SimulateSpend JSON checks.
	simOK := SimulateSpend(vid, string(agent), string(seller), 100000, false)
	uassert.True(t, strings.Contains(simOK, `"allowed":true`), "expected allowed:true in "+simOK)
	uassert.True(t, strings.Contains(simOK, `"code":"OK"`), "expected code OK in "+simOK)

	simQueue := SimulateSpend(vid, string(agent), string(seller), 350000, false)
	uassert.True(t, strings.Contains(simQueue, `"requiresApproval":true`), "expected requiresApproval:true in "+simQueue)

	simDeny := SimulateSpend(vid, string(agent), string(attacker), 4000000, false)
	uassert.True(t, strings.Contains(simDeny, `"allowed":false`), "expected allowed:false in "+simDeny)
	uassert.True(t, strings.Contains(simDeny, policy.CodeRecipientDenied), "expected recipient denied in "+simDeny)

	// Record off-chain blocked threat onto on-chain audit trail.
	testing.SetRealm(testing.NewUserRealm(agent))
	evID := RecordBlockedAttempt(cross(cur), vid, agent, attacker, 4000000, policy.CodeRecipientDenied, "prompt-injection blocked by ochyro-mcp")
	uassert.True(t, strings.HasPrefix(evID, "e"), "expected event id")

	// Verify all 3 gnoweb Render routes!
	home := Render("")
	uassert.True(t, strings.Contains(home, "Ochyro"), "home missing title")
	uassert.True(t, strings.Contains(home, "Demo Vault"), "home missing vault")

	detail := Render("v/" + vid)
	uassert.True(t, strings.Contains(detail, "DemoBot"), "detail missing session label")
	uassert.True(t, strings.Contains(detail, "prompt-injection blocked by ochyro-mcp"), "detail missing audit log")

	apiJSON := Render("api/vault/" + vid)
	uassert.True(t, strings.Contains(apiJSON, `"blockedCount":1`), "api json missing blockedCount")
	uassert.True(t, strings.Contains(apiJSON, `"sessions":[`), "api json missing sessions")
}
