package tranche

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	testSponsor   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testRecipient = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	testArbiter   = chain.PackageAddress("tranche/test/arbiter")
	testStranger  = chain.PackageAddress("tranche/test/stranger")
)

func resetState() {
	nextGrantID = 1
	grantsByID = make(map[uint64]*Grant)
	grantIDs = nil
	auditLog = nil
	totalDeposited = 0
	totalClaimed = 0
	totalRefunded = 0
}

func assertPanicsWith(t *testing.T, wantSub string, fn func()) {
	t.Helper()
	recovered := revive(fn)
	if recovered == nil {
		t.Fatalf("expected panic containing %q, but did not panic", wantSub)
	}
	msg := ""
	switch v := recovered.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "non-string panic"
	}
	if !strings.Contains(msg, wantSub) {
		t.Fatalf("panic %q does not contain %q", msg, wantSub)
	}
}

func fundAndCreate(
	cur realm,
	sponsor, recipient, arbiter address,
	title, summary string,
	startH, cliffH, endH, streamAmt int64,
	milestones string,
	sendUgnot int64,
) uint64 {
	pkgAddr := chain.PackageAddress(realmPath)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(UgnotDenom, sendUgnot)))
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(UgnotDenom, sendUgnot)))
	return CreateGrant(cross(cur), recipient, arbiter, title, summary, startH, cliffH, endH, streamAmt, milestones)
}

func TestFullHybridLifecycleAndConservation(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(1000)

	// 1.0 GNOT stream over [1000, 2000] with cliff at 1200 + 2 milestones totaling 1.5 GNOT
	id := fundAndCreate(
		cur,
		testSponsor, testRecipient, testArbiter,
		"Deterministic Indexer SDK", "Deterministic RPC indexer with full tests",
		1000, 1200, 2000, 1000000,
		"Architecture Spec:500000;Mainnet Release:1000000",
		2500000,
	)
	if id != 1 {
		t.Fatalf("expected grant id 1, got %d", id)
	}
	if !VerifyConservation() {
		t.Fatal("conservation invariant failed right after CreateGrant")
	}

	// Before cliff (height 1199): claimable must be 0
	testing.SetHeight(1199)
	if got := EstimateClaimable(id, 0); got != 0 {
		t.Fatalf("expected 0 claimable before cliff, got %d", got)
	}
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	assertPanicsWith(t, "nothing claimable", func() {
		Claim(cross(cur), id)
	})

	// At cliff (height 1200 = 20% of 1,000,000 = 200,000 ugnot)
	testing.SetHeight(1200)
	ro := banker.NewReadonlyBanker()
	beforeBal := ro.GetCoin(testRecipient, UgnotDenom)
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	claimed1 := Claim(cross(cur), id)
	if claimed1 != 200000 {
		t.Fatalf("expected cliff claim 200000, got %d", claimed1)
	}
	if gotBal := ro.GetCoin(testRecipient, UgnotDenom); gotBal != beforeBal+200000 {
		t.Fatalf("recipient balance mismatch: got %d, want %d", gotBal, beforeBal+200000)
	}
	if !VerifyConservation() {
		t.Fatal("conservation failed after cliff claim")
	}

	// Recipient submits SHA-256 deliverable proof for milestone 0
	digest := HashDeliverable("github.com/example/indexer@v0.1.0-spec")
	if len(digest) != 64 {
		t.Fatalf("unexpected digest length: %d", len(digest))
	}
	testing.SetHeight(1300)
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	SubmitProof(cross(cur), id, 0, digest, "Spec PR merged")

	// Unauthorized stranger cannot approve milestone
	testing.SetRealm(testing.NewUserRealm(testStranger))
	assertPanicsWith(t, "only sponsor or arbiter", func() {
		ApproveMilestone(cross(cur), id, 0)
	})

	// Sponsor approves milestone 0 -> unlocks 500,000 ugnot
	testing.SetRealm(testing.NewUserRealm(testSponsor))
	ApproveMilestone(cross(cur), id, 0)

	// At height 1500: stream vested = 500,000 + milestone0 = 500,000 -> total earned 1,000,000 - 200,000 claimed = 800,000
	testing.SetHeight(1500)
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	claimed2 := Claim(cross(cur), id)
	if claimed2 != 800000 {
		t.Fatalf("expected mid-grant claim 800000, got %d", claimed2)
	}

	// Arbiter can also approve milestone 1
	testing.SetRealm(testing.NewUserRealm(testArbiter))
	ApproveMilestone(cross(cur), id, 1)

	// Advance past endHeight -> final claim collects remaining 1,500,000 and closes grant as COMPLETED
	testing.SetHeight(2500)
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	claimed3 := Claim(cross(cur), id)
	if claimed3 != 1500000 {
		t.Fatalf("expected final claim 1500000, got %d", claimed3)
	}
	g := grantsByID[id]
	if g.Status != StatusCompleted || g.LockedBalance() != 0 {
		t.Fatalf("expected COMPLETED with 0 locked, got status=%s locked=%d", g.Status, g.LockedBalance())
	}
	if !VerifyConservation() {
		t.Fatal("conservation failed after completion")
	}
}

func TestPauseResumeAndCancelSettlement(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	// 1,000,000 stream over [100, 200] + 500,000 milestone
	id := fundAndCreate(
		cur,
		testSponsor, testRecipient, "",
		"Streaming Payroll", "Monthly contributor rail",
		100, 100, 200, 1000000,
		"Audit Report:500000",
		1500000,
	)

	// Advance to 130 -> 300,000 vested; sponsor pauses stream
	testing.SetHeight(130)
	testing.SetRealm(testing.NewUserRealm(testSponsor))
	PauseStream(cross(cur), id)

	// Advance to 180 while paused -> effective height stays 130 -> still 300,000 claimable
	testing.SetHeight(180)
	if got := EstimateClaimable(id, 0); got != 300000 {
		t.Fatalf("paused stream should freeze at 300000, got %d", got)
	}

	// Resume at 180 (50 blocks paused), then advance to 200 -> effective height 150 -> 500,000 vested
	testing.SetRealm(testing.NewUserRealm(testSponsor))
	ResumeStream(cross(cur), id)
	testing.SetHeight(200)
	if got := EstimateClaimable(id, 0); got != 500000 {
		t.Fatalf("resumed stream at eff 150 should be 500000, got %d", got)
	}

	// Sponsor cancels at height 200:
	// Recipient gets exact 500,000 earned; sponsor recovers 500,000 unvested + 500,000 unapproved = 1,000,000
	ro := banker.NewReadonlyBanker()
	recBefore := ro.GetCoin(testRecipient, UgnotDenom)
	spBefore := ro.GetCoin(testSponsor, UgnotDenom)

	testing.SetRealm(testing.NewUserRealm(testSponsor))
	toRec, toSp := CancelGrant(cross(cur), id)
	if toRec != 500000 || toSp != 1000000 {
		t.Fatalf("cancel split mismatch: rec=%d sp=%d, want 500000/1000000", toRec, toSp)
	}
	if ro.GetCoin(testRecipient, UgnotDenom) != recBefore+500000 {
		t.Fatal("recipient did not receive settled cancel payout")
	}
	if ro.GetCoin(testSponsor, UgnotDenom) != spBefore+1000000 {
		t.Fatal("sponsor did not receive exact unvested refund")
	}
	if grantsByID[id].Status != StatusCancelled || grantsByID[id].LockedBalance() != 0 {
		t.Fatal("cancelled grant did not close cleanly")
	}
	if !VerifyConservation() {
		t.Fatal("conservation failed after cancel")
	}
}

func TestDisputeFreezeAndArbiterResolution(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(500)

	id := fundAndCreate(
		cur,
		testSponsor, testRecipient, testArbiter,
		"Smart Escrow", "Arbiter-backed milestone build",
		500, 500, 500, 0,
		"Delivery:1000000",
		1000000,
	)

	// Recipient opens dispute
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	OpenDispute(cross(cur), id, "Deliverable shipped; sponsor unresponsive")

	// Sponsor cannot unilaterally cancel while DISPUTED
	testing.SetRealm(testing.NewUserRealm(testSponsor))
	assertPanicsWith(t, "cannot cancel grant in status DISPUTED", func() {
		CancelGrant(cross(cur), id)
	})

	// Stranger cannot resolve dispute
	testing.SetRealm(testing.NewUserRealm(testStranger))
	assertPanicsWith(t, "only designated arbiter", func() {
		ResolveDispute(cross(cur), id, 700000, "nope")
	})

	// Arbiter cannot over-allocate beyond locked balance
	testing.SetRealm(testing.NewUserRealm(testArbiter))
	assertPanicsWith(t, "recipient payout must be within", func() {
		ResolveDispute(cross(cur), id, 1000001, "overflow")
	})

	// Arbiter awards 750,000 to recipient and refunds 250,000 to sponsor
	toRec, toSp := ResolveDispute(cross(cur), id, 750000, "Core features verified; minor polish missing")
	if toRec != 750000 || toSp != 250000 {
		t.Fatalf("unexpected dispute split: %d / %d", toRec, toSp)
	}
	if grantsByID[id].Status != StatusResolved || grantsByID[id].LockedBalance() != 0 {
		t.Fatal("disputed grant did not resolve cleanly")
	}
	if !VerifyConservation() {
		t.Fatal("conservation failed after dispute resolution")
	}
}

func TestSecurityValidationAndRenderSanitization(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	// Underfunded deposit must panic
	assertPanicsWith(t, "must equal stream + milestones", func() {
		fundAndCreate(cur, testSponsor, testRecipient, "", "Bad Fund", "", 100, 100, 200, 500000, "", 499999)
	})

	// Foreign coin denomination must panic
	testing.SetRealm(testing.NewUserRealm(testSponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 500000)))
	assertPanicsWith(t, "exact ugnot deposit required", func() {
		CreateGrant(cross(cur), testRecipient, "", "Foreign", "", 100, 100, 200, 500000, "")
	})

	// Invalid proof hash rejected
	id := fundAndCreate(
		cur,
		testSponsor, testRecipient, "",
		"Clean | <script> `Title` [bad]", "Summary | line\nbreak",
		100, 100, 200, 200000,
		"M1:300000",
		500000,
	)
	testing.SetRealm(testing.NewUserRealm(testRecipient))
	assertPanicsWith(t, "64-character hex SHA-256", func() {
		SubmitProof(cross(cur), id, 0, "not-a-hash", "bad")
	})

	// Verify Render output across all routes + sanitization
	home := Render("")
	if !strings.Contains(home, "VERIFIED (100% backed)") || strings.Contains(home, "<script>") {
		t.Fatalf("unexpected home render: %s", home)
	}
	detail := Render("grant/1")
	if !strings.Contains(detail, "Grant #1") || !strings.Contains(detail, "0.500000 GNOT") {
		t.Fatalf("unexpected detail render: %s", detail)
	}
	ledger := Render("ledger")
	if !strings.Contains(ledger, "CREATED") {
		t.Fatalf("unexpected ledger render: %s", ledger)
	}
	statsJSON := Render("stats.json")
	if !strings.Contains(statsJSON, `"solvent":true`) || !strings.Contains(statsJSON, `"deposited_ugnot":500000`) {
		t.Fatalf("unexpected stats JSON: %s", statsJSON)
	}
	grantsJSON := Render("grants.json")
	if !strings.Contains(grantsJSON, `"grants":[`) || !strings.Contains(grantsJSON, `"id":1`) {
		t.Fatalf("unexpected grants JSON: %s", grantsJSON)
	}
	if !strings.Contains(Render("grant/999"), "not found") {
		t.Fatal("missing grant should render not found cleanly")
	}
}

func TestCreateGrantRejectsCodeRealmCaller(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/proxy"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(UgnotDenom, 500000)))
	assertPanicsWith(t, "requires a direct user call", func() {
		CreateGrant(cross(cur), testRecipient, "", "Proxy Attack", "", 100, 100, 200, 500000, "")
	})
}

