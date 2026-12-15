package hearthescrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetRealmForTest() {
	realmAddr = chain.PackageAddress(RealmPkgPath)
	questSeq = 0
	quests = avl.NewTree()
	builders = avl.NewTree()
	arbiters = avl.NewTree()
	proofIndex = avl.NewTree()
	totalEscrowedUgnot = 0
	totalReleasedUgnot = 0
	totalRefundedUgnot = 0
	totalArbiterFeesUgnot = 0
	openQuestCount = 0
	activeQuestCount = 0
	completedQuestCount = 0
	cancelledQuestCount = 0
	expiredQuestCount = 0
	initRouter()
}

// fundOriginSend credits the vault address and attaches ugnot to OriginSend.
// Callers MUST call testing.SetRealm(testing.NewUserRealm(caller)) directly in
// the test frame right after this so SetRealm applies to the calling frame.
func fundOriginSend(ugnot int64) {
	coins := chain.Coins{chain.NewCoin("ugnot", ugnot)}
	testing.IssueCoins(VaultAddress(), coins)
	testing.SetOriginSend(coins)
}

func clearOriginSend() {
	testing.SetOriginSend(chain.Coins{})
}

func assertPanicsContaining(t *testing.T, substr string, fn func()) {
	rec := revive(fn)
	if rec == nil {
		t.Fatalf("expected panic containing %q, but call succeeded", substr)
	}
	msg := ""
	switch v := rec.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "non-string panic"
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("panic %q does not contain expected substring %q", msg, substr)
	}
}

func TestFullHappyPathMultiMilestoneAndReputation(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_alpha")
	builder := testutils.TestAddress("builder_nova")
	arbiter := testutils.TestAddress("arbiter_sage")

	roBank := banker.NewReadonlyBanker()
	builderBefore := roBank.GetCoin(builder, "ugnot")

	// 1. Patron creates an Open 3-milestone quest with prime odd deposit 10,000,007 ugnot
	deposit := int64(10_000_007)
	fundOriginSend(deposit)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(
		cross(cur),
		"Build Gno Indexer SDK",
		"Zero-dependency Go & TypeScript ABCI query SDK for Onyx testnet.",
		"tooling",
		arbiter,
		"",
		"Spec & Types,Core RPC Client,Docs & Tests",
		"2000,5000,3000",
		250,
		100,
		2000,
	)
	clearOriginSend()

	if qid != 1 || QuestCount() != 1 || TotalValueLocked() != deposit {
		t.Fatalf("unexpected post-create state: qid=%d count=%d tvl=%d", qid, QuestCount(), TotalValueLocked())
	}

	// 2. Builder applies & Patron assigns builder
	testing.SetRealm(testing.NewUserRealm(builder))
	ApplyForQuest(cross(cur), qid, "Experienced Gno core tooling builder with 100% test coverage.", "https://github.com/webinstudio/sdk")

	testing.SetRealm(testing.NewUserRealm(patron))
	AssignBuilder(cross(cur), qid, builder)

	// 3. Builder submits and Patron approves all 3 milestones
	proofs := []string{
		"https://github.com/webinstudio/sdk/pull/1",
		"https://github.com/webinstudio/sdk/pull/2",
		"ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi",
	}
	var totalPaid int64
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(builder))
		SubmitMilestone(cross(cur), qid, i, proofs[i], "abc1234", "Shipped with unit tests")

		testing.SetRealm(testing.NewUserRealm(patron))
		paid := ApproveMilestone(cross(cur), qid, i)
		totalPaid += paid
	}

	if totalPaid != deposit {
		t.Fatalf("conservation violated: totalPaid=%d != deposit=%d", totalPaid, deposit)
	}
	if TotalValueLocked() != 0 {
		t.Fatalf("expected TVL=0 after full payout, got %d", TotalValueLocked())
	}
	builderAfter := roBank.GetCoin(builder, "ugnot")
	if builderAfter-builderBefore != deposit {
		t.Fatalf("builder bank delta mismatch: got=%d want=%d", builderAfter-builderBefore, deposit)
	}

	// 4. Verify Guild Reputation & Cross-Realm Milestone Proof API
	xp, rank, ms, qs, earned := GetBuilderStats(builder)
	// 3 milestones * 100 XP + 150 completion bonus = 450 XP => Master
	if xp != 450 || rank != "Master" || ms != 3 || qs != 1 || earned != deposit {
		t.Fatalf("unexpected builder stats: xp=%d rank=%s ms=%d qs=%d earned=%d", xp, rank, ms, qs, earned)
	}
	ok, gotBuilder, gotURL, gotCommit, gotPaid := VerifyMilestoneProof(qid, 1)
	if !ok || gotBuilder != builder || gotURL != proofs[1] || gotCommit != "abc1234" || gotPaid <= 0 {
		t.Fatalf("VerifyMilestoneProof failed: ok=%t builder=%s url=%s commit=%s paid=%d", ok, gotBuilder, gotURL, gotCommit, gotPaid)
	}

	_, _, solvent := VerifySolvency()
	if !solvent {
		t.Fatalf("solvency invariant failed")
	}
}

func TestCrowdfundedTopUpAndProRataCancelRefund(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_crowdfund")
	sponsorB := testutils.TestAddress("sponsor_beta")
	arbiter := testutils.TestAddress("arbiter_cf")

	roBank := banker.NewReadonlyBanker()
	patronBefore := roBank.GetCoin(patron, "ugnot")
	sponsorBefore := roBank.GetCoin(sponsorB, "ugnot")

	// Patron seeds 3,000,000 ugnot; Sponsor B tops up 1,000,000 ugnot (75% / 25%)
	fundOriginSend(3_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Co-Sponsored Audit", "Security review", "security", arbiter, "", "Audit,Fixes", "5000,5000", 200, 20, 500)
	clearOriginSend()

	fundOriginSend(1_000_000)
	testing.SetRealm(testing.NewUserRealm(sponsorB))
	TopUpQuest(cross(cur), qid)
	clearOriginSend()

	if TotalValueLocked() != 4_000_000 {
		t.Fatalf("expected TVL=4000000, got %d", TotalValueLocked())
	}

	// Patron cancels open quest => exact pro-rata refunds to both Patron and Sponsor B!
	testing.SetRealm(testing.NewUserRealm(patron))
	CancelOpenQuest(cross(cur), qid)

	patronDelta := roBank.GetCoin(patron, "ugnot") - patronBefore
	sponsorDelta := roBank.GetCoin(sponsorB, "ugnot") - sponsorBefore
	if patronDelta != 3_000_000 || sponsorDelta != 1_000_000 {
		t.Fatalf("pro-rata refund mismatch: patron=%d sponsor=%d", patronDelta, sponsorDelta)
	}
	if TotalValueLocked() != 0 {
		t.Fatalf("expected TVL=0 after cancel, got %d", TotalValueLocked())
	}
}

func TestAntiGhostingTimeoutPayout(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_ghost")
	builder := testutils.TestAddress("builder_patient")
	arbiter := testutils.TestAddress("arbiter_ghost")

	roBank := banker.NewReadonlyBanker()
	before := roBank.GetCoin(builder, "ugnot")

	fundOriginSend(2_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Anti-Ghosting Test", "Timeout release check", "realms", arbiter, builder, "Single Deliverable", "10000", 100, 15, 500)
	clearOriginSend()

	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/delivered", "deadbeef", "Ready for review")

	// Must panic before review window elapses
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(builder))
	assertPanicsContaining(t, "review window has not elapsed", func() {
		ClaimTimeoutPayout(cross(cur), qid, 0)
	})

	// Succeeds once 15 blocks have elapsed
	testing.SkipHeights(6)
	testing.SetRealm(testing.NewUserRealm(builder))
	paid := ClaimTimeoutPayout(cross(cur), qid, 0)
	if paid != 2_000_000 || roBank.GetCoin(builder, "ugnot")-before != 2_000_000 {
		t.Fatalf("timeout claim payout failed: paid=%d", paid)
	}
}

func TestDisputeFreezesTimeoutAndThreeWaySplitConservesFunds(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_disp")
	builder := testutils.TestAddress("builder_disp")
	arbiter := testutils.TestAddress("arbiter_disp")

	roBank := banker.NewReadonlyBanker()
	pBefore := roBank.GetCoin(patron, "ugnot")
	bBefore := roBank.GetCoin(builder, "ugnot")
	aBefore := roBank.GetCoin(arbiter, "ugnot")

	// Odd prime escrow amount + 400 bps (4%) arbiter fee
	amt := int64(5_000_003)
	fundOriginSend(amt)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Disputed Escrow", "Split verification", "defi", arbiter, builder, "Delivery", "10000", 400, 15, 500)
	clearOriginSend()

	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/partial", "cafe123", "Partial implementation")

	// Patron opens dispute
	testing.SetRealm(testing.NewUserRealm(patron))
	OpenDispute(cross(cur), qid, 0, "Core swap math works but missing slippage checks")

	// Even after review window passes, builder CANNOT claim timeout payout while disputed!
	testing.SkipHeights(30)
	testing.SetRealm(testing.NewUserRealm(builder))
	assertPanicsContaining(t, "milestone must be Submitted", func() {
		ClaimTimeoutPayout(cross(cur), qid, 0)
	})

	// Non-arbiter CANNOT resolve dispute
	testing.SetRealm(testing.NewUserRealm(patron))
	assertPanicsContaining(t, "only designated arbiter", func() {
		ResolveDispute(cross(cur), qid, 0, 0, "Trying to self-resolve")
	})

	// Independent arbiter awards 70% to builder, 30% back to patron (after 4% fee)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	bAmt, pRef, aAmt := ResolveDispute(cross(cur), qid, 0, 7000, "Core logic verified; 30% withheld for missing slippage guard")

	if bAmt+pRef+aAmt != amt {
		t.Fatalf("3-way split conservation violated: %d+%d+%d != %d", bAmt, pRef, aAmt, amt)
	}
	if roBank.GetCoin(builder, "ugnot")-bBefore != bAmt ||
		roBank.GetCoin(patron, "ugnot")-pBefore != pRef ||
		roBank.GetCoin(arbiter, "ugnot")-aBefore != aAmt {
		t.Fatalf("bank deltas do not match split return values")
	}
	if TotalValueLocked() != 0 {
		t.Fatalf("expected TVL=0 after resolution, got %d", TotalValueLocked())
	}
}

func TestReclaimExpiredProtectsSubmittedMilestones(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_exp")
	builder := testutils.TestAddress("builder_exp")
	arbiter := testutils.TestAddress("arbiter_exp")

	roBank := banker.NewReadonlyBanker()
	pBefore := roBank.GetCoin(patron, "ugnot")

	fundOriginSend(4_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Expiring Quest", "Two milestones", "ai", arbiter, builder, "M1,M2", "5000,5000", 0, 100, 50)
	clearOriginSend()

	// Builder submits M1 before deadline, leaves M2 pending
	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/m1", "111aaa", "M1 complete")

	// Cannot reclaim before deadline
	testing.SetRealm(testing.NewUserRealm(patron))
	assertPanicsContaining(t, "deadline has not yet passed", func() {
		ReclaimExpiredQuest(cross(cur), qid)
	})

	// Advance past deadline (duration=50)
	testing.SkipHeights(55)
	testing.SetRealm(testing.NewUserRealm(patron))
	reclaimed := ReclaimExpiredQuest(cross(cur), qid)

	// Only M2 (2,000,000 ugnot) is refunded; M1 remains protected in Submitted status!
	if reclaimed != 2_000_000 || roBank.GetCoin(patron, "ugnot")-pBefore != 2_000_000 {
		t.Fatalf("expected 2000000 reclaimed for M2 only, got %d", reclaimed)
	}
	if TotalValueLocked() != 2_000_000 {
		t.Fatalf("expected 2000000 still escrowed for submitted M1, got %d", TotalValueLocked())
	}
}

func TestAdversarialSecurityGuards(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_sec")
	attacker := testutils.TestAddress("attacker_eve")
	arbiter := testutils.TestAddress("arbiter_sec")

	// 1. Rejects non-EOA code realm on coin-accepting CreateQuest (confused-deputy guard)
	testing.IssueCoins(VaultAddress(), chain.Coins{chain.NewCoin("ugnot", 100_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100_000)})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/hearthescrow"))
	assertPanicsContaining(t, "direct EOA call", func() {
		CreateQuest(cross(cur), "MITM Attempt", "Should fail", "realms", arbiter, "", "M1", "10000", 0, 10, 50)
	})

	// 2. Rejects foreign denom coins
	testing.SetOriginSend(chain.Coins{chain.NewCoin("fakecoin", 100_000)})
	testing.SetRealm(testing.NewUserRealm(patron))
	assertPanicsContaining(t, "ugnot only", func() {
		CreateQuest(cross(cur), "Foreign Coin", "Should fail", "realms", arbiter, "", "M1", "10000", 0, 10, 50)
	})

	// 3. Rejects dust deposit (< 1000 ugnot)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 999)})
	testing.SetRealm(testing.NewUserRealm(patron))
	assertPanicsContaining(t, "below 1000 ugnot minimum", func() {
		CreateQuest(cross(cur), "Dust Spam", "Should fail", "realms", arbiter, "", "M1", "10000", 0, 10, 50)
	})

	// 4. Rejects patron self-arbitration & over-capped arbiter fee
	fundOriginSend(500_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	assertPanicsContaining(t, "cannot act as independent arbiter", func() {
		CreateQuest(cross(cur), "Self Arbiter", "Should fail", "realms", patron, "", "M1", "10000", 0, 10, 50)
	})
	assertPanicsContaining(t, "arbiterFeeBps must be 0..500", func() {
		CreateQuest(cross(cur), "Greedy Arbiter", "Should fail", "realms", arbiter, "", "M1", "10000", 501, 10, 50)
	})

	// 5. Create valid quest, then test unauthorized actions & XSS URL rejection
	qid := CreateQuest(cross(cur), "Security Test [x](javascript:alert(1))", "Clean summary", "security", arbiter, attacker, "M1", "10000", 100, 10, 50)
	clearOriginSend()

	// Unsafe proof URL rejected
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertPanicsContaining(t, "https:// or ipfs://", func() {
		SubmitMilestone(cross(cur), qid, 0, "javascript:alert(1)", "abc", "XSS attempt")
	})

	// Unauthorized approve rejected
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/ok", "abc", "Valid link")
	assertPanicsContaining(t, "only patron can approve", func() {
		ApproveMilestone(cross(cur), qid, 0)
	})
}

func TestRenderRoutesAndJSONReadAPIs(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_ui")
	builder := testutils.TestAddress("builder_ui")
	arbiter := testutils.TestAddress("arbiter_ui")

	fundOriginSend(3_500_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Render [Test](javascript:bad)", "Verify GnoWeb output", "frontend", arbiter, builder, "Design,Build", "4000,6000", 200, 20, 500)
	clearOriginSend()

	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/ui", "f00ba7", "Delivered")
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), qid, 0)

	// Verify all Render() routes return rich sanitized Markdown + base64 SVGs
	home := Render("")
	if !strings.Contains(home, "HearthEscrow") || !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing header or SVG chart")
	}
	if strings.Contains(home, "[Test](javascript:bad)") {
		t.Fatalf("home render failed to sanitize malicious markdown link")
	}

	detail := Render("quest/1")
	if !strings.Contains(detail, "Quest #1") || !strings.Contains(detail, "Quest Milestone Timeline") {
		t.Fatalf("quest detail render missing timeline SVG")
	}

	passport := Render("builder/" + builder.String())
	if !strings.Contains(passport, "Builder Guild Passport") || !strings.Contains(passport, "data:image/svg+xml;base64,") {
		t.Fatalf("builder passport render missing guild crest SVG")
	}

	lb := Render("leaderboard")
	if !strings.Contains(lb, "Guild Hall of Fame") {
		t.Fatalf("leaderboard render missing heading")
	}

	docket := Render("arbiter/" + arbiter.String())
	if !strings.Contains(docket, "Independent Arbiter Docket") {
		t.Fatalf("arbiter docket render missing heading")
	}

	stats := Render("stats")
	if !strings.Contains(stats, "Live Solvency") || !strings.Contains(stats, "HearthEscrow Solvency Seal") {
		t.Fatalf("stats render missing solvency seal SVG")
	}

	notFound := Render("unknown/path`tick`")
	if !strings.Contains(notFound, "404") {
		t.Fatalf("expected 404 page")
	}

	// Verify JSON read APIs for companion web frontend vm/qeval
	summaryJSON := GetProtocolSummaryJSON()
	if !strings.Contains(summaryJSON, `"solvent":true`) || !strings.Contains(summaryJSON, `"quests_total":1`) {
		t.Fatalf("unexpected protocol summary JSON: %s", summaryJSON)
	}
	questsJSON := GetQuestsJSON(0, 10)
	if !strings.Contains(questsJSON, `"category":"frontend"`) {
		t.Fatalf("unexpected quests JSON: %s", questsJSON)
	}
	lbJSON := GetLeaderboardJSON(10)
	if !strings.Contains(lbJSON, builder.String()) {
		t.Fatalf("unexpected leaderboard JSON: %s", lbJSON)
	}
}

func TestCoSponsorProRataDisputeRefundAndRepeatTopUp(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_multi")
	sponsorB := testutils.TestAddress("sponsor_multi_b")
	sponsorC := testutils.TestAddress("sponsor_multi_c")
	builder := testutils.TestAddress("builder_multi")
	arbiter := testutils.TestAddress("arbiter_multi")

	roBank := banker.NewReadonlyBanker()
	p0 := roBank.GetCoin(patron, "ugnot")
	b0 := roBank.GetCoin(sponsorB, "ugnot")
	c0 := roBank.GetCoin(sponsorC, "ugnot")
	dev0 := roBank.GetCoin(builder, "ugnot")
	arb0 := roBank.GetCoin(arbiter, "ugnot")

	// Patron: 2,000,000; Sponsor B: 500,000 + 500,000 (merged = 1,000,000); Sponsor C: 1,000,003
	// Total = 4,000,003 ugnot (prime odd total)
	fundOriginSend(2_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Multi-Sponsor Grant", "Crowdfunded module", "community", arbiter, builder, "Full Delivery", "10000", 250, 20, 500)
	clearOriginSend()

	fundOriginSend(500_000)
	testing.SetRealm(testing.NewUserRealm(sponsorB))
	TopUpQuest(cross(cur), qid)
	clearOriginSend()

	fundOriginSend(500_000)
	testing.SetRealm(testing.NewUserRealm(sponsorB))
	TopUpQuest(cross(cur), qid)
	clearOriginSend()

	fundOriginSend(1_000_003)
	testing.SetRealm(testing.NewUserRealm(sponsorC))
	TopUpQuest(cross(cur), qid)
	clearOriginSend()

	q := getQuestOrPanic(qid)
	if len(q.Contributors) != 3 {
		t.Fatalf("expected Sponsor B repeat top-up to merge into 3 contributors, got %d", len(q.Contributors))
	}

	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/grant", "777888", "Submitted")

	testing.SetRealm(testing.NewUserRealm(patron))
	OpenDispute(cross(cur), qid, 0, "Only 35% of specification delivered")

	testing.SetRealm(testing.NewUserRealm(arbiter))
	bAmt, pRef, aAmt := ResolveDispute(cross(cur), qid, 0, 3500, "Partial delivery verified; 35% builder / 65% pro-rata refund")

	pDelta := roBank.GetCoin(patron, "ugnot") - p0
	bDelta := roBank.GetCoin(sponsorB, "ugnot") - b0
	cDelta := roBank.GetCoin(sponsorC, "ugnot") - c0
	devDelta := roBank.GetCoin(builder, "ugnot") - dev0
	arbDelta := roBank.GetCoin(arbiter, "ugnot") - arb0

	if pDelta+bDelta+cDelta != pRef {
		t.Fatalf("pro-rata sponsor refund conservation violated: %d+%d+%d != %d", pDelta, bDelta, cDelta, pRef)
	}
	if pDelta+bDelta+cDelta+devDelta+arbDelta != 4_000_003 {
		t.Fatalf("global 5-party conservation violated: total=%d", pDelta+bDelta+cDelta+devDelta+arbDelta)
	}
	if devDelta != bAmt || arbDelta != aAmt {
		t.Fatalf("builder/arbiter delta mismatch")
	}
	_, _, solvent := VerifySolvency()
	if !solvent {
		t.Fatalf("solvency failed after multi-sponsor dispute split")
	}
}

func TestDoubleSettlementAndReplayPrevention(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_replay")
	builder := testutils.TestAddress("builder_replay")
	arbiter := testutils.TestAddress("arbiter_replay")

	fundOriginSend(1_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	qid := CreateQuest(cross(cur), "Replay Guard Quest", "State machine hardening", "security", arbiter, "", "Core", "10000", 100, 10, 500)
	clearOriginSend()

	// Duplicate application rejected
	testing.SetRealm(testing.NewUserRealm(builder))
	ApplyForQuest(cross(cur), qid, "Ready to build cleanly", "https://github.com/webinstudio/r1")
	assertPanicsContaining(t, "already applied", func() {
		ApplyForQuest(cross(cur), qid, "Applying twice", "https://github.com/webinstudio/r1")
	})

	// Assign builder; cancelling Active quest must fail
	testing.SetRealm(testing.NewUserRealm(patron))
	AssignBuilder(cross(cur), qid, builder)
	assertPanicsContaining(t, "only unassigned Open quests", func() {
		CancelOpenQuest(cross(cur), qid)
	})

	// Submit once, second submit fails
	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/pr1", "aaa111", "Done")
	assertPanicsContaining(t, "not in Pending state", func() {
		SubmitMilestone(cross(cur), qid, 0, "https://github.com/webinstudio/pr2", "bbb222", "Replay")
	})

	// Approve once, second approve & dispute & timeout claim all fail
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), qid, 0)
	assertPanicsContaining(t, "quest is not active", func() {
		ApproveMilestone(cross(cur), qid, 0)
	})
	testing.SetRealm(testing.NewUserRealm(builder))
	assertPanicsContaining(t, "quest is not active", func() {
		ClaimTimeoutPayout(cross(cur), qid, 0)
	})
}

func TestLeaderboardOrderingAndQueryFilters(cur realm, t *testing.T) {
	resetRealmForTest()

	patron := testutils.TestAddress("patron_lb")
	builderA := testutils.TestAddress("builder_lb_a")
	builderB := testutils.TestAddress("builder_lb_b")
	arbiter := testutils.TestAddress("arbiter_lb")

	// Builder A completes 1 quest with 1 milestone (250 XP)
	fundOriginSend(1_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	q1 := CreateQuest(cross(cur), "Alpha Tool", "Tooling quest", "tooling", arbiter, builderA, "M1", "10000", 0, 10, 500)
	clearOriginSend()
	testing.SetRealm(testing.NewUserRealm(builderA))
	SubmitMilestone(cross(cur), q1, 0, "https://github.com/webinstudio/a", "a1", "done")
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), q1, 0)

	// Builder B completes 1 quest with 3 milestones (450 XP -> must rank #1 ahead of Builder A)
	fundOriginSend(3_000_000)
	testing.SetRealm(testing.NewUserRealm(patron))
	q2 := CreateQuest(cross(cur), "Beta Realm", "DeFi quest", "defi", arbiter, builderB, "M1,M2,M3", "3000,3000,4000", 0, 10, 500)
	clearOriginSend()
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(builderB))
		SubmitMilestone(cross(cur), q2, i, "https://github.com/webinstudio/b", "b1", "done")
		testing.SetRealm(testing.NewUserRealm(patron))
		ApproveMilestone(cross(cur), q2, i)
	}

	lb := GetLeaderboardJSON(10)
	posB := strings.Index(lb, builderB.String())
	posA := strings.Index(lb, builderA.String())
	if posB < 0 || posA < 0 || posB >= posA {
		t.Fatalf("expected Builder B (450 XP) ahead of Builder A (250 XP) in leaderboard: %s", lb)
	}

	filtered := Render("?category=tooling&status=completed")
	if !strings.Contains(filtered, "Alpha Tool") || strings.Contains(filtered, "Beta Realm") {
		t.Fatalf("category filter did not isolate Alpha Tool: %s", filtered)
	}
}
