package steward

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward/policy"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	ownerA   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	guardA   = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	agentA   = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	workerA  = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	arbiterA = address("g16dverxg6s6vzha89k22c3zusx6sug5ycjyjq2j")
)

func resetStewardState(t *testing.T) {
	t.Helper()
	vaultSeq = seqid.ID(0)
	mandateSeq = seqid.ID(0)
	proposalSeq = seqid.ID(0)
	escrowSeq = seqid.ID(0)
	auditSeq = seqid.ID(0)
	vaults = avl.NewTree()
	mandates = avl.NewTree()
	proposals = avl.NewTree()
	escrows = avl.NewTree()
	audits = avl.NewTree()
	totalTrackedUgnot = 0
	totalDisbursed = 0
}

func assertPanicsMsg(t *testing.T, substr string, fn func()) {
	t.Helper()
	rec := revive(fn)
	if rec == nil {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	var msg string
	switch v := rec.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "panic"
	}
	if substr != "" && !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

var stewardRealmAddr = chain.PackageAddress("gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward")

func fundRealm(cur realm, amount int64) {
	_ = cur
	testing.IssueCoins(stewardRealmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
}

func clearOriginSend() {
	testing.SetOriginSend(nil)
}

func TestVaultMandateTimelockAndGuardianLifecycle(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	// 1. Owner creates Vault #1 with initial deposit of 5,000 ugnot.
	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 5000)
	vid := CreateVault(cross(cur), "Ops Treasury", guardA, 10)
	clearOriginSend()
	if vid != 1 {
		t.Fatalf("expected vault id 1, got %d", vid)
	}

	// Deposit another 2,000 ugnot.
	fundRealm(cur, 2000)
	Deposit(cross(cur), vid)
	clearOriginSend()

	v := mustVault(vid)
	if v.Available != 7000 || v.TotalDeposited != 7000 {
		t.Fatalf("expected 7000 available/deposited, got %d/%d", v.Available, v.TotalDeposited)
	}

	// 2. Owner creates Mandate #1 for agentA: maxPerTx=1000, windowCap=2500/20blks,
	// timelockThreshold=500, allowlist=[workerA], sessionMode=SessionBounded.
	mid := CreateMandate(
		cross(cur), vid, agentA, "Bounty Ops",
		1000, 2500, 20, 5, 500, 500,
		policy.DestAllowlist, workerA.String(), "",
		policy.SessionBounded, 300, 900,
	)
	if mid != 1 {
		t.Fatalf("expected mandate id 1, got %d", mid)
	}

	// 3. Read-only QuoteSpend checks.
	qOk := QuoteSpend(vid, mid, agentA, workerA, 400)
	if !strings.Contains(qOk, `"action":"EXECUTE"`) {
		t.Fatalf("expected EXECUTE quote, got %s", qOk)
	}
	qTl := QuoteSpend(vid, mid, agentA, workerA, 800)
	if !strings.Contains(qTl, `"action":"TIMELOCK"`) {
		t.Fatalf("expected TIMELOCK quote, got %s", qTl)
	}
	qDeny := QuoteSpend(vid, mid, agentA, arbiterA, 200)
	if !strings.Contains(qDeny, `"action":"DENY"`) {
		t.Fatalf("expected DENY quote for non-allowlisted target, got %s", qDeny)
	}

	// 4. Immediate compliant spend by agentA (400 ugnot -> workerA).
	rb := banker.NewReadonlyBanker()
	beforeWorker := rb.GetCoin(workerA, DenomUgnot)
	testing.SetRealm(testing.NewUserRealm(agentA))
	pid0 := Spend(cross(cur), vid, mid, workerA, 400, "Bounty #1")
	if pid0 != 0 {
		t.Fatalf("expected immediate execution (pid=0), got %d", pid0)
	}
	if rb.GetCoin(workerA, DenomUgnot) != beforeWorker+400 {
		t.Fatalf("worker did not receive 400 ugnot")
	}
	if v.Available != 6600 || v.TotalSpent != 400 {
		t.Fatalf("unexpected vault balances after spend: avail=%d spent=%d", v.Available, v.TotalSpent)
	}

	// 5. Over-threshold spend queues Proposal #1 (800 ugnot > 500 threshold).
	pid1 := Spend(cross(cur), vid, mid, workerA, 800, "Large grant")
	if pid1 != 1 {
		t.Fatalf("expected queued proposal 1, got %d", pid1)
	}
	if v.Available != 5800 || v.TimelockLocked != 800 {
		t.Fatalf("expected 5800 avail / 800 timelock locked, got %d / %d", v.Available, v.TimelockLocked)
	}

	// Cannot execute before ExecuteAfterHeight (100 + 10 = 110).
	assertPanicsMsg(t, "timelock not elapsed", func() {
		ExecuteQueuedSpend(cross(cur), pid1)
	})

	// Advance height to 110 and execute!
	testing.SetHeight(110)
	ExecuteQueuedSpend(cross(cur), pid1)
	if rb.GetCoin(workerA, DenomUgnot) != beforeWorker+1200 {
		t.Fatalf("worker balance mismatch after queued execute")
	}
	if v.TimelockLocked != 0 || v.TotalSpent != 1200 {
		t.Fatalf("unexpected post-execute vault state: locked=%d spent=%d", v.TimelockLocked, v.TotalSpent)
	}

	// 6. Queue Proposal #2 (600 ugnot) and Guardian vetoes it!
	pid2 := Spend(cross(cur), vid, mid, workerA, 600, "Suspicious payout")
	if v.Available != 5200 || v.TimelockLocked != 600 {
		t.Fatalf("expected 5200/600 before veto, got %d/%d", v.Available, v.TimelockLocked)
	}
	testing.SetRealm(testing.NewUserRealm(guardA))
	VetoQueuedSpend(cross(cur), pid2, "Unverified invoice")
	if v.Available != 5800 || v.TimelockLocked != 0 {
		t.Fatalf("expected funds unlocked back to 5800 after veto, got %d/%d", v.Available, v.TimelockLocked)
	}

	// 7. Guardian freezes vault -> agentA spend must fail; Owner unfreezes -> succeeds.
	FreezeVault(cross(cur), vid)
	testing.SetRealm(testing.NewUserRealm(agentA))
	assertPanicsMsg(t, "frozen", func() {
		Spend(cross(cur), vid, mid, workerA, 100, "Blocked while frozen")
	})

	testing.SetRealm(testing.NewUserRealm(ownerA))
	UnfreezeVault(cross(cur), vid)
	testing.SetRealm(testing.NewUserRealm(agentA))
	Spend(cross(cur), vid, mid, workerA, 100, "Resumed after unfreeze")
	if v.Available != 5700 {
		t.Fatalf("expected 5700 available, got %d", v.Available)
	}

	// Check VaultJSON snapshot.
	vj := VaultJSON(vid)
	if !strings.Contains(vj, `"available_ugnot":5700`) || !strings.Contains(vj, `"frozen":false`) {
		t.Fatalf("unexpected VaultJSON: %s", vj)
	}
}

func TestMilestoneEscrowLifecycles(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(200)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 10000)
	vid := CreateVault(cross(cur), "Escrow Vault", guardA, 5)
	clearOriginSend()

	rawArtifact := "steward-milestone-v1-deliverable"
	sum := sha256.Sum256([]byte(rawArtifact))
	proofHex := hex.EncodeToString(sum[:])

	// 1. Happy path: Create -> SubmitDeliverable -> VerifyDeliverableHash -> ApproveEscrow
	eid1 := CreateEscrow(cross(cur), vid, workerA, arbiterA, 3000, proofHex, 250, "Build Indexer")
	v := mustVault(vid)
	if v.Available != 7000 || v.EscrowLocked != 3000 {
		t.Fatalf("expected 7000/3000, got %d/%d", v.Available, v.EscrowLocked)
	}

	rb := banker.NewReadonlyBanker()
	beforeW := rb.GetCoin(workerA, DenomUgnot)

	testing.SetRealm(testing.NewUserRealm(workerA))
	SubmitDeliverable(cross(cur), eid1, proofHex, "https://github.com/example/steward/releases/v1")
	if !VerifyDeliverableHash(eid1, rawArtifact) {
		t.Fatalf("expected sha256 deliverable verification to pass")
	}
	if VerifyDeliverableHash(eid1, "tampered") {
		t.Fatalf("expected tampered artifact to fail hash verification")
	}

	testing.SetRealm(testing.NewUserRealm(ownerA))
	ApproveEscrow(cross(cur), eid1)
	if rb.GetCoin(workerA, DenomUgnot) != beforeW+3000 {
		t.Fatalf("worker did not receive 3000 ugnot")
	}
	if v.EscrowLocked != 0 || v.TotalSpent != 3000 {
		t.Fatalf("expected 0 locked / 3000 spent, got %d/%d", v.EscrowLocked, v.TotalSpent)
	}

	// 2. Dispute path: Create -> Submit -> Dispute -> Arbiter awards Worker; and Refund path.
	eid2 := CreateEscrow(cross(cur), vid, workerA, arbiterA, 1500, "spec2", 250, "Audit Report")
	eid3 := CreateEscrow(cross(cur), vid, workerA, arbiterA, 1500, "spec3", 250, "UI Polish")

	testing.SetRealm(testing.NewUserRealm(workerA))
	SubmitDeliverable(cross(cur), eid2, "proof2", "https://example.com/audit")
	DisputeEscrow(cross(cur), eid2, "Owner unresponsive")

	testing.SetRealm(testing.NewUserRealm(ownerA))
	DisputeEscrow(cross(cur), eid3, "Incomplete scope")

	testing.SetRealm(testing.NewUserRealm(arbiterA))
	ResolveDispute(cross(cur), eid2, true)
	ResolveDispute(cross(cur), eid3, false)

	if rb.GetCoin(workerA, DenomUgnot) != beforeW+4500 {
		t.Fatalf("expected worker to receive +1500 on eid2")
	}
	if v.Available != 5500 || v.EscrowLocked != 0 {
		t.Fatalf("expected 5500 available after eid3 refund, got %d (locked=%d)", v.Available, v.EscrowLocked)
	}

	// 3. Expiration path: Create -> advance past deadline -> ReclaimExpiredEscrow.
	testing.SetRealm(testing.NewUserRealm(ownerA))
	eid4 := CreateEscrow(cross(cur), vid, workerA, arbiterA, 1000, "spec4", 260, "Timed Task")
	testing.SetHeight(261)
	ReclaimExpiredEscrow(cross(cur), eid4)
	if v.Available != 5500 || v.EscrowLocked != 0 {
		t.Fatalf("expected 5500 available after reclaim, got %d", v.Available)
	}
	ej := EscrowJSON(eid1)
	if !strings.Contains(ej, `"status":"RELEASED"`) {
		t.Fatalf("unexpected EscrowJSON: %s", ej)
	}
}

func TestCanonicalScopedCapabilityIntegrationAndRenderRoutes(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(300)

	// Verify policy.NewScopedCapability works with a real canonical RealmSend Banker.
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin(DenomUgnot, 1000)))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	sc := policy.NewScopedCapability(b, cur.Address(), DenomUgnot, policy.Rule{
		MaxPerTx:     200,
		WindowCap:    400,
		WindowBlocks: 10,
		DestMode:     policy.DestAllowlist,
		Allowlist:    []address{workerA},
	})
	defer sc.Close()
	sc.Send(workerA, 150)
	if sc.RemainingInWindow() != 250 {
		t.Fatalf("expected 250 remaining, got %d", sc.RemainingInWindow())
	}

	// Populate data and verify all gnoweb Render() routes.
	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 4000)
	vid := CreateVault(cross(cur), "Render Vault", guardA, 5)
	clearOriginSend()
	mid := CreateMandate(cross(cur), vid, agentA, "Ops", 500, 1000, 10, 5, 300, 500, policy.DestAllowlist, workerA.String(), "", policy.SessionBounded, 200, 600)
	eid := CreateEscrow(cross(cur), vid, workerA, arbiterA, 500, "abc123", 400, "Docs Milestone")

	home := Render("")
	if !strings.Contains(home, "Steward") || !strings.Contains(home, "Render Vault") {
		t.Fatalf("home render missing expected content: %s", home)
	}
	vaultPage := Render("vault/1")
	if !strings.Contains(vaultPage, "Vault #1") || !strings.Contains(vaultPage, "Delegated Mandates") || !strings.Contains(vaultPage, "Docs Milestone") {
		t.Fatalf("vault render missing expected sections: %s", vaultPage)
	}
	mandatePage := Render("vault/1/mandate/1")
	if !strings.Contains(mandatePage, "Mandate #1") || !strings.Contains(mandatePage, "BOUNDED") {
		t.Fatalf("mandate render missing expected content: %s", mandatePage)
	}
	escrowPage := Render("escrow/1")
	if !strings.Contains(escrowPage, "Escrow #1") || !strings.Contains(escrowPage, "abc123") {
		t.Fatalf("escrow render missing expected content: %s", escrowPage)
	}
	auditPage := Render("audit")
	if !strings.Contains(auditPage, `VAULT\_CREATED`) || !strings.Contains(auditPage, `ESCROW\_CREATED`) {
		t.Fatalf("audit render missing expected events: %s", auditPage)
	}
	_ = runtime.ChainHeight()
	_ = mid
	_ = eid
}
