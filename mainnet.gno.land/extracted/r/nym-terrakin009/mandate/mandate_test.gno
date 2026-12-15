package mandate

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var cur realm

func resetRealmState() {
	vaults = avl.NewTree()
	vaultSeq = seqid.ID(0)
	vaultOrder = nil
	totalAuditCount = 0
	totalEscalations = 0
	totalFrozenEvents = 0
}

func TestVaultLifecycle_AndPhantomOriginSendGuard(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner")
	stranger := testutils.TestAddress("stranger")
	realmAddr := cur.Address()

	// Non-EOA realm cannot create a vault (anti-phantom-OriginSend guard).
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/caller"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	uassert.AbortsWithMessage(t, cur, ErrNonUserFunding.Error(), func() {
		CreateVault(cross(cur), "Spoofed")
	})

	// Owner creates funded vault
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(100)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Ops Vault")
	uassert.Equal(t, "v1", vid)

	// Deposit more
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetHeight(101)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	Deposit(cross(cur), vid)

	v := mustGetVault(vid)
	uassert.Equal(t, int64(6_000_000), v.Balance)
	uassert.Equal(t, int64(6_000_000), v.TotalDeposited)

	// Stranger cannot withdraw
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(102)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		Withdraw(cross(cur), vid, 1_000_000)
	})

	// Owner withdraws 2 GNOT
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(103)
	Withdraw(cross(cur), vid, 2_000_000)
	uassert.Equal(t, int64(4_000_000), v.Balance)

	bnk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(2_000_000), bnk.GetCoin(owner, "ugnot"))
	uassert.Equal(t, int64(4_000_000), bnk.GetCoin(realmAddr, "ugnot"))
}

func TestExecuteSpend_InstantAndBlockedRogueAndConservation(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner2")
	agent := testutils.TestAddress("agent2")
	dest := testutils.TestAddress("dest2")
	rogueDest := testutils.TestAddress("rogueDest2")
	stranger := testutils.TestAddress("stranger2")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(200)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Ops Vault")

	// Non-owner cannot issue mandate
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(201)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		IssueMandate(cross(cur), vid, agent, "Agent", 500_000, 2_000_000, 100, 2_500_000, dest.String(), "ops_spend", true, 1000)
	})

	// Owner issues mandate
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(202)
	IssueMandate(cross(cur), vid, agent, "Agent Alpha", 500_000, 2_000_000, 100, 2_500_000, dest.String(), "ops_spend,bounty_payout", true, 1000)

	// Stranger trying to call ExecuteSpend gets DENY:NO_MANDATE (caller spoofing blocked)
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetHeight(203)
	resSpoof := ExecuteSpend(cross(cur), vid, rogueDest, 100_000, "ops_spend", "spoof")
	uassert.Equal(t, "DENY:NO_MANDATE", resSpoof)

	// Agent executes allowed instant spend
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(204)
	resOK := ExecuteSpend(cross(cur), vid, dest, 400_000, "ops_spend", "cloud rpc")
	uassert.True(t, strings.HasPrefix(resOK, "ALLOW_INSTANT:"))

	// Agent tries blocked rogue spend (over hard cap) -> DENY, zero funds moved
	testing.SetHeight(205)
	resHard := ExecuteSpend(cross(cur), vid, dest, 2_500_000, "ops_spend", "rogue")
	uassert.Equal(t, "DENY:EXCEEDS_HARD_CAP", resHard)

	// Agent tries blocked action tag -> DENY, zero funds moved
	testing.SetHeight(206)
	resTag := ExecuteSpend(cross(cur), vid, dest, 100_000, "drain_all", "bad tag")
	uassert.Equal(t, "DENY:ACTION_NOT_ALLOWED", resTag)

	// Verify balance conservation invariant
	v := mustGetVault(vid)
	bnk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(400_000), bnk.GetCoin(dest, "ugnot"))
	uassert.Equal(t, int64(0), bnk.GetCoin(rogueDest, "ugnot"))
	uassert.Equal(t, int64(4_600_000), v.Balance)
	uassert.Equal(t, v.Balance, bnk.GetCoin(realmAddr, "ugnot"))
}

func TestIssueMandate_UpdatePreservesWindowTracker(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_pres")
	agent := testutils.TestAddress("agent_pres")
	dest := testutils.TestAddress("dest_pres")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(100)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Ops Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(101)
	IssueMandate(cross(cur), vid, agent, "Agent", 1_000_000, 1_500_000, 50, 1_500_000, dest.String(), "ops_spend", false, 0)

	// Agent spends 1_000_000
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(102)
	res1 := ExecuteSpend(cross(cur), vid, dest, 1_000_000, "ops_spend", "first")
	uassert.True(t, strings.HasPrefix(res1, "ALLOW_INSTANT:"))

	// Owner updates mandate; window tracker MUST still remember the 1_000_000 spent at block 102
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(103)
	IssueMandate(cross(cur), vid, agent, "Agent Updated", 1_000_000, 1_500_000, 50, 1_500_000, dest.String(), "ops_spend", false, 0)

	// Spending 600_000 at block 104 makes 1_600_000 > 1_500_000 -> DENY:WINDOW_BUDGET_EXCEEDED
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(104)
	res2 := ExecuteSpend(cross(cur), vid, dest, 600_000, "ops_spend", "exceed")
	uassert.Equal(t, "DENY:WINDOW_BUDGET_EXCEEDED", res2)
}

func TestEscalationLifecycle_ApproveRejectDoubleApproveAndFreeze(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_esc")
	agent := testutils.TestAddress("agent_esc")
	dest := testutils.TestAddress("dest_esc")
	newDest := testutils.TestAddress("new_dest_esc")
	stranger := testutils.TestAddress("stranger_esc")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(300)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Esc Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(301)
	IssueMandate(cross(cur), vid, agent, "Agent Esc", 500_000, 2_000_000, 100, 2_500_000, dest.String(), "ops_spend", true, 0)

	// High-value tx (> AutoApproveMax) escalates to e1
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(302)
	resEsc1 := ExecuteSpend(cross(cur), vid, dest, 1_200_000, "ops_spend", "audit vendor")
	uassert.Equal(t, "ESCALATE_PENDING:e1", resEsc1)

	// Unlisted recipient escalates to e2
	testing.SetHeight(303)
	resEsc2 := ExecuteSpend(cross(cur), vid, newDest, 100_000, "ops_spend", "new payee")
	uassert.Equal(t, "ESCALATE_PENDING:e2", resEsc2)

	// Non-owner cannot approve e1
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetHeight(304)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		ApproveEscalation(cross(cur), vid, "e1")
	})

	// Freeze blocks BOTH ExecuteSpend AND ApproveEscalation!
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(305)
	EmergencyFreeze(cross(cur), vid)

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(306)
	uassert.Equal(t, "DENY:POLICY_FROZEN", ExecuteSpend(cross(cur), vid, dest, 10_000, "ops_spend", "during freeze"))

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(307)
	uassert.AbortsWithMessage(t, cur, ErrVaultFrozen.Error(), func() {
		ApproveEscalation(cross(cur), vid, "e1")
	})

	// Withdraw STILL works while frozen (owner escape hatch)
	Withdraw(cross(cur), vid, 500_000)

	// Unfreeze restores operations
	testing.SetHeight(308)
	UnfreezeVault(cross(cur), vid)

	// Approve e1
	testing.SetHeight(309)
	appRes := ApproveEscalation(cross(cur), vid, "e1")
	uassert.True(t, strings.HasPrefix(appRes, "APPROVED:"))

	// Double-approve MUST panic
	uassert.AbortsWithMessage(t, cur, ErrEscalationResolved.Error(), func() {
		ApproveEscalation(cross(cur), vid, "e1")
	})

	// Reject e2
	RejectEscalation(cross(cur), vid, "e2", "unknown payee")

	bnk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(1_200_000), bnk.GetCoin(dest, "ugnot"))
	uassert.Equal(t, int64(0), bnk.GetCoin(newDest, "ugnot"))
	v := mustGetVault(vid)
	uassert.Equal(t, int64(0), v.PendingCount)
	uassert.Equal(t, int64(3_300_000), v.Balance)
}

func TestRevokeMandate_AndCrossRealmGuard(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_rev")
	agent := testutils.TestAddress("agent_rev")
	dest := testutils.TestAddress("dest_rev")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	testing.SetHeight(400)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	vid := CreateVault(cross(cur), "Revoke Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(401)
	IssueMandate(cross(cur), vid, agent, "Temp Agent", 500_000, 1_000_000, 50, 1_500_000, dest.String(), "bounty_payout", false, 0)

	// Direct EOA cannot call AuthorizeAction (cross-realm only)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(402)
	uassert.AbortsWithMessage(t, cur, ErrCrossRealmCallerOnly.Error(), func() {
		AuthorizeAction(cross(cur), vid, agent, dest, 100_000, "bounty_payout", "direct eoa")
	})

	// Simulated cross-realm call succeeds when origin caller == agent
	testing.SetOriginCaller(agent)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/nym-terrakin009/mandate_demo"))
	testing.SetHeight(403)
	ok, out, detail := AuthorizeAction(cross(cur), vid, agent, dest, 300_000, "bounty_payout", "b1")
	uassert.True(t, ok)
	uassert.Equal(t, "ALLOW_INSTANT", out)
	uassert.True(t, strings.HasPrefix(detail, "a"))

	// Cross-realm call with mismatched agent panics (spoof prevention)
	testing.SetOriginCaller(testutils.TestAddress("randomUser"))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/realm"))
	uassert.AbortsWithMessage(t, cur, ErrInvalidAgentIdentity.Error(), func() {
		AuthorizeAction(cross(cur), vid, agent, dest, 100_000, "bounty_payout", "spoof")
	})

	// Revoke mandate -> subsequent cross-realm call denied
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetHeight(404)
	RevokeMandate(cross(cur), vid, agent)

	testing.SetOriginCaller(agent)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/nym-terrakin009/mandate_demo"))
	testing.SetHeight(405)
	ok2, out2, detail2 := AuthorizeAction(cross(cur), vid, agent, dest, 100_000, "bounty_payout", "after revoke")
	uassert.False(t, ok2)
	uassert.Equal(t, "DENY", out2)
	uassert.Equal(t, "POLICY_FROZEN", detail2)
}

func TestQueriesAndRenderRoutes(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_ren")
	agent := testutils.TestAddress("agent_ren")
	dest := testutils.TestAddress("dest_ren")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(500)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Render Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(501)
	IssueMandate(cross(cur), vid, agent, "Treasury Bot", 500_000, 2_000_000, 100, 2_500_000, dest.String(), "ops_spend", true, 0)

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(502)
	ExecuteSpend(cross(cur), vid, dest, 500_000, "ops_spend", "rpc node")
	ExecuteSpend(cross(cur), vid, dest, 900_000, "ops_spend", "vendor invoice")
	ExecuteSpend(cross(cur), vid, dest, 4_000_000, "ops_spend", "rogue")

	// SimulateSpend JSON check
	simOK := SimulateSpend(vid, agent, dest, 250_000, "ops_spend")
	uassert.True(t, strings.Contains(simOK, `"outcome":"ALLOW_INSTANT"`))
	simDeny := SimulateSpend(vid, agent, dest, 3_000_000, "ops_spend")
	uassert.True(t, strings.Contains(simDeny, `"reasonCode":"EXCEEDS_HARD_CAP"`))

	// Overview & Vault JSON checks
	ov := GetOverviewJSON()
	uassert.True(t, strings.Contains(ov, `"vaultCount":1`))
	vj := GetVaultJSON(vid)
	uassert.True(t, strings.Contains(vj, `"label":"Treasury Bot"`))
	uassert.True(t, strings.Contains(vj, `"windowUsed":500000`))

	// Render routes
	rHome := Render("")
	uassert.True(t, strings.Contains(rHome, "Mandate"))
	uassert.True(t, strings.Contains(rHome, "v1"))

	rVault := Render("vault/v1")
	uassert.True(t, strings.Contains(rVault, "Treasury Bot"))
	uassert.True(t, strings.Contains(rVault, "Emergency Freeze"))
	uassert.True(t, strings.Contains(rVault, "20%"))

	rQueue := Render("queue/v1")
	uassert.True(t, strings.Contains(rQueue, "e1"))
	uassert.True(t, strings.Contains(rQueue, "ApproveEscalation"))

	rAudit := Render("audit/v1?outcome=DENY")
	uassert.True(t, strings.Contains(rAudit, "EXCEEDS_HARD_CAP"))
	uassert.False(t, strings.Contains(rAudit, "rpc node"))

	rDocs := Render("docs")
	uassert.True(t, strings.Contains(rDocs, "AuthorizeAction"))
	uassert.True(t, strings.Contains(rDocs, "SimulateSpend"))

	rMiss := Render("vault/v999")
	urequire.True(t, strings.Contains(rMiss, "Route Not Found"))
}

func TestWatchtowerGuardian_LeastPrivilegeFreezeOnly(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_guard")
	guardian := testutils.TestAddress("guardian_watch")
	agent := testutils.TestAddress("agent_guard")
	dest := testutils.TestAddress("dest_guard")
	stranger := testutils.TestAddress("stranger_guard")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 4_000_000)))
	testing.SetHeight(600)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 4_000_000)))
	vid := CreateVault(cross(cur), "Guardian Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(601)
	IssueMandate(cross(cur), vid, agent, "Ops Bot", 200_000, 1_000_000, 100, 1_500_000, dest.String(), "ops_spend", true, 0)

	// Non-owner cannot configure guardian
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		SetGuardian(cross(cur), vid, guardian)
	})

	// Owner sets guardian
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	SetGuardian(cross(cur), vid, guardian)
	uassert.Equal(t, guardian, mustGetVault(vid).Guardian)

	// Agent creates an escalation before freeze
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(602)
	uassert.Equal(t, "ESCALATE_PENDING:e1", ExecuteSpend(cross(cur), vid, dest, 500_000, "ops_spend", "big spend"))

	// Guardian CAN freeze in 1 tx
	testing.SetRealm(testing.NewUserRealm(guardian))
	testing.SetOriginCaller(guardian)
	testing.SetHeight(603)
	EmergencyFreeze(cross(cur), vid)
	uassert.True(t, mustGetVault(vid).Frozen)

	// Guardian CANNOT unfreeze, withdraw, approve, or change guardian
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		UnfreezeVault(cross(cur), vid)
	})
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		Withdraw(cross(cur), vid, 100_000)
	})
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		ApproveEscalation(cross(cur), vid, "e1")
	})
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		SetGuardian(cross(cur), vid, stranger)
	})

	// Owner unfreezes and clears guardian
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(604)
	UnfreezeVault(cross(cur), vid)
	SetGuardian(cross(cur), vid, "")
	uassert.Equal(t, address(""), mustGetVault(vid).Guardian)

	// Former guardian can no longer freeze
	testing.SetRealm(testing.NewUserRealm(guardian))
	testing.SetOriginCaller(guardian)
	testing.SetHeight(605)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		EmergencyFreeze(cross(cur), vid)
	})
}

func TestEscalationSafeguards_CancelExpiryAndQueueCap(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_q")
	agent := testutils.TestAddress("agent_q")
	dest := testutils.TestAddress("dest_q")
	stranger := testutils.TestAddress("stranger_q")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(700)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "Queue Vault")

	testing.SetOriginSend(chain.Coins{})
	SetEscalationTTL(cross(cur), vid, 10)
	IssueMandate(cross(cur), vid, agent, "Queue Agent", 100_000, 1_000_000, 100, 2_000_000, dest.String(), "ops_spend", true, 0)

	// Create e1 at height 701 -> expires after height 711
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(701)
	uassert.Equal(t, "ESCALATE_PENDING:e1", ExecuteSpend(cross(cur), vid, dest, 300_000, "ops_spend", "expiring req"))

	// Create e2 and let agent cancel it
	uassert.Equal(t, "ESCALATE_PENDING:e2", ExecuteSpend(cross(cur), vid, dest, 300_000, "ops_spend", "cancel me"))

	// Stranger cannot cancel e2
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		CancelEscalation(cross(cur), vid, "e2")
	})

	// Agent cancels e2 -> pending count drops from 2 to 1
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	CancelEscalation(cross(cur), vid, "e2")
	uassert.Equal(t, int64(1), mustGetVault(vid).PendingCount)

	// Cannot prune e1 before expiry height 711
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	testing.SetHeight(710)
	uassert.AbortsWithMessage(t, cur, ErrNotExpired.Error(), func() {
		PruneExpiredEscalation(cross(cur), vid, "e1")
	})

	// After expiry (height 712), owner cannot approve e1; anyone can prune it
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetHeight(712)
	uassert.AbortsWithMessage(t, cur, ErrEscalationExpired.Error(), func() {
		ApproveEscalation(cross(cur), vid, "e1")
	})

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	PruneExpiredEscalation(cross(cur), vid, "e1")
	uassert.Equal(t, int64(0), mustGetVault(vid).PendingCount)
	uassert.Equal(t, StatusExpired, mustGetEscalation(mustGetVault(vid), "e1").Status)

	// Fill queue to MaxPendingEscalations (25) -> 26th returns DENY:QUEUE_FULL
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetHeight(720)
	var lastEsc string
	for i := 0; i < MaxPendingEscalations; i++ {
		res := ExecuteSpend(cross(cur), vid, dest, 300_000, "ops_spend", "flood")
		urequire.True(t, strings.HasPrefix(res, "ESCALATE_PENDING:"))
		lastEsc = strings.TrimPrefix(res, "ESCALATE_PENDING:")
	}
	uassert.Equal(t, int64(MaxPendingEscalations), mustGetVault(vid).PendingCount)

	// SimulateSpend and ExecuteSpend both report QUEUE_FULL
	simFull := SimulateSpend(vid, agent, dest, 300_000, "ops_spend")
	uassert.True(t, strings.Contains(simFull, `"reasonCode":"QUEUE_FULL"`))
	uassert.Equal(t, "DENY:QUEUE_FULL", ExecuteSpend(cross(cur), vid, dest, 300_000, "ops_spend", "overflow"))

	// Cancelling one frees a slot
	CancelEscalation(cross(cur), vid, lastEsc)
	resAfter := ExecuteSpend(cross(cur), vid, dest, 300_000, "ops_spend", "slot reopened")
	uassert.True(t, strings.HasPrefix(resAfter, "ESCALATE_PENDING:"))

	// Verify seqid numeric ordering in GetVaultJSON: e10 must appear BEFORE e9 (newest-first)
	vj := GetVaultJSON(vid)
	idx10 := strings.Index(vj, `"id":"e10"`)
	idx9 := strings.Index(vj, `"id":"e9"`)
	uassert.True(t, idx10 >= 0 && idx9 >= 0 && idx10 < idx9)
}

func TestWindowTrackerDisabled_DoesNotGrowState(cur realm, t *testing.T) {
	resetRealmState()
	owner := testutils.TestAddress("owner_nw")
	agent := testutils.TestAddress("agent_nw")
	dest := testutils.TestAddress("dest_nw")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetHeight(800)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	vid := CreateVault(cross(cur), "NoWindow Vault")

	testing.SetOriginSend(chain.Coins{})
	IssueMandate(cross(cur), vid, agent, "Flat Agent", 500_000, 1_000_000, 0, 0, dest.String(), "ops_spend", false, 0)

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	for i := 0; i < 5; i++ {
		testing.SetHeight(801 + int64(i))
		res := ExecuteSpend(cross(cur), vid, dest, 100_000, "ops_spend", "flat spend")
		uassert.True(t, strings.HasPrefix(res, "ALLOW_INSTANT:"))
	}
	m := getMandate(mustGetVault(vid), agent)
	uassert.Equal(t, 0, m.Tracker.EntriesCount())
}
