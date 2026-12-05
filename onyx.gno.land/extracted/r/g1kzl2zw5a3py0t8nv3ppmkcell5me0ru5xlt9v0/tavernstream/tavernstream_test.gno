package tavernstream

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1kzl2zw5a3py0t8nv3ppmkcell5me0ru5xlt9v0/tavernstream"

func setupUserCallWithCoins(cur realm, user address, amount int64) {
	realmAddr := chain.PackageAddress(testPkgPath)
	coins := chain.Coins{{Denom: DenomUgnot, Amount: amount}}
	testing.IssueCoins(user, coins)
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(coins)
	// Simulate Gno VM coin transfer from user to realm before entering realm function.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(user, realmAddr, coins)
}

func resetState() {
	streamSeq = 0
	bountySeq = 0
	streams = avl.NewTree()
	bounties = avl.NewTree()
	totalLockedUgnot = 0
	totalDisbursedUgnot = 0
	totalRefundedUgnot = 0
	disputesResolved = 0
}

func TestStreamFullLifecycleWithCliff(cur realm, t *testing.T) {
	resetState()
	sponsor := testutils.TestAddress("sponsor_stream")
	recipient := testutils.TestAddress("recipient_stream")
	b := banker.NewReadonlyBanker()

	// 10 GNOT over 100s with 25s cliff (5 blocks = 25s, 20 blocks = 100s in GnoVM test clock)
	setupUserCallWithCoins(cur, sponsor, 10_000_000)
	id := CreateStream(cross(cur), recipient, "Core Contributor Q4", 25, 100, true)
	if id != 1 {
		t.Fatalf("expected stream ID 1, got %d", id)
	}
	if totalLockedUgnot != 10_000_000 {
		t.Fatalf("expected locked 10_000_000, got %d", totalLockedUgnot)
	}

	// Before cliff (skip 2 blocks = 10s < 25s): preview must be 0
	testing.SkipHeights(2)
	if preview := PreviewClaimable(id); preview != 0 {
		t.Fatalf("before cliff preview must be 0, got %d", preview)
	}

	// Skip 8 more blocks (total 10 blocks = 50s -> 50% vested = 5,000,000 ugnot)
	testing.SkipHeights(8)
	testing.SetRealm(testing.NewUserRealm(recipient))
	testing.SetOriginSend(nil)
	claimed1 := ClaimStream(cross(cur), id)
	if claimed1 != 5_000_000 {
		t.Fatalf("expected 5_000_000 at midpoint, got %d", claimed1)
	}
	if got := b.GetCoin(recipient, DenomUgnot); got != 5_000_000 {
		t.Fatalf("recipient balance mismatch: got %d", got)
	}

	// Skip 12 more blocks (total 22 blocks = 110s > 100s -> remaining 5,000,000 ugnot)
	testing.SkipHeights(12)
	testing.SetRealm(testing.NewUserRealm(recipient))
	claimed2 := ClaimStream(cross(cur), id)
	if claimed2 != 5_000_000 {
		t.Fatalf("expected remaining 5_000_000, got %d", claimed2)
	}
	if totalLockedUgnot != 0 || totalDisbursedUgnot != 10_000_000 {
		t.Fatalf("accounting mismatch: locked=%d disbursed=%d", totalLockedUgnot, totalDisbursedUgnot)
	}
	if mustGetStream(id).Status != StreamCompleted {
		t.Fatalf("expected COMPLETED status")
	}
}

func TestStreamCancelConservationAndIrrevocableGuard(cur realm, t *testing.T) {
	resetState()
	sponsor := testutils.TestAddress("sponsor_cancel")
	recipient := testutils.TestAddress("recipient_cancel")
	b := banker.NewReadonlyBanker()

	setupUserCallWithCoins(cur, sponsor, 8_000_000)
	id := CreateStream(cross(cur), recipient, "Cancelable Grant", 0, 100, true)

	// Advance 5 blocks = 25s (25% vested = 2,000,000 ugnot to recipient, 6,000,000 back to sponsor)
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(nil)
	toRec, toSpon := CancelStream(cross(cur), id)
	if toRec != 2_000_000 || toSpon != 6_000_000 {
		t.Fatalf("unexpected cancel split: rec=%d spon=%d", toRec, toSpon)
	}
	if b.GetCoin(recipient, DenomUgnot) != 2_000_000 || b.GetCoin(sponsor, DenomUgnot) != 6_000_000 {
		t.Fatalf("banker balances diverged after cancel")
	}
	if totalLockedUgnot != 0 {
		t.Fatalf("expected 0 locked after cancel, got %d", totalLockedUgnot)
	}

	// Irrevocable stream must abort on cancel
	setupUserCallWithCoins(cur, sponsor, 4_000_000)
	irrevID := CreateStream(cross(cur), recipient, "Irrevocable Grant", 0, 100, false)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "tavernstream: stream is irrevocable", func() {
		CancelStream(cross(cur), irrevID)
	})
}

func TestBountyMilestoneApprovalAndDisputeQuorum(cur realm, t *testing.T) {
	resetState()
	sponsor := testutils.TestAddress("bounty_sponsor")
	builder := testutils.TestAddress("bounty_builder")
	arb1 := testutils.TestAddress("arbiter_1")
	arb2 := testutils.TestAddress("arbiter_2")
	arb3 := testutils.TestAddress("arbiter_3")
	b := banker.NewReadonlyBanker()

	// Fund 3 milestones: 2 GNOT + 3 GNOT + 5 GNOT = 10 GNOT
	setupUserCallWithCoins(cur, sponsor, 10_000_000)
	bid := CreateBounty(
		cross(cur),
		builder, arb1, arb2, arb3,
		"GnoVM Gas Profiler",
		"Architecture Spec,Core Implementation,Audit & Docs",
		"2000000,3000000,5000000",
		500,
	)

	// Milestone 0: submit -> sponsor approves -> 2,000,000 ugnot to builder
	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(nil)
	SubmitMilestone(cross(cur), bid, 0, "ipfs://bafybeispec001")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	paid0 := ApproveMilestone(cross(cur), bid, 0)
	if paid0 != 2_000_000 || b.GetCoin(builder, DenomUgnot) != 2_000_000 {
		t.Fatalf("milestone 0 payout failed: paid=%d bal=%d", paid0, b.GetCoin(builder, DenomUgnot))
	}

	// Milestone 1: submit -> sponsor disputes -> 2-of-3 arbiters vote Split5050 (code=3)
	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitMilestone(cross(cur), bid, 1, "https://github.com/tranviet28/tavernstream/commit/abc123")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	OpenDispute(cross(cur), bid, 1, "Missing edge-case unit tests")

	testing.SetRealm(testing.NewUserRealm(arb1))
	res1 := VoteDispute(cross(cur), bid, 1, 3)
	if res1 != "VOTE_RECORDED" {
		t.Fatalf("first vote should not reach quorum, got %s", res1)
	}
	// Double-vote by arb1 must abort
	uassert.AbortsWithMessage(t, cur, "tavernstream: arbiter already voted", func() {
		VoteDispute(cross(cur), bid, 1, 3)
	})

	testing.SetRealm(testing.NewUserRealm(arb2))
	res2 := VoteDispute(cross(cur), bid, 1, 3)
	if res2 != "SPLIT_50_50" {
		t.Fatalf("expected SPLIT_50_50 verdict, got %s", res2)
	}
	if b.GetCoin(builder, DenomUgnot) != 3_500_000 || b.GetCoin(sponsor, DenomUgnot) != 1_500_000 {
		t.Fatalf("split payout wrong: builder=%d sponsor=%d", b.GetCoin(builder, DenomUgnot), b.GetCoin(sponsor, DenomUgnot))
	}

	// Milestone 2: builder misses deadline -> sponsor reclaims 5,000,000 ugnot
	testing.SkipHeights(105) // 525s > 500s deadline
	testing.SetRealm(testing.NewUserRealm(sponsor))
	reclaimed := ReclaimExpiredBounty(cross(cur), bid)
	if reclaimed != 5_000_000 {
		t.Fatalf("expected reclaim 5_000_000, got %d", reclaimed)
	}
	if totalLockedUgnot != 0 || totalDisbursedUgnot != 3_500_000 || totalRefundedUgnot != 6_500_000 || disputesResolved != 1 {
		t.Fatalf("final bounty accounting broken: locked=%d disbursed=%d refunded=%d disputes=%d",
			totalLockedUgnot, totalDisbursedUgnot, totalRefundedUgnot, disputesResolved)
	}
}

func TestDisputeDeadlock111FallbackAndRenderRoutes(cur realm, t *testing.T) {
	resetState()
	sponsor := testutils.TestAddress("deadlock_sponsor")
	builder := testutils.TestAddress("deadlock_builder")
	arb1 := testutils.TestAddress("deadlock_a1")
	arb2 := testutils.TestAddress("deadlock_a2")
	arb3 := testutils.TestAddress("deadlock_a3")

	setupUserCallWithCoins(cur, sponsor, 1_000_001)
	bid := CreateBounty(cross(cur), builder, arb1, arb2, arb3, "Deadlock Test", "Single Delivery", "1000001", 300)

	testing.SetRealm(testing.NewUserRealm(builder))
	testing.SetOriginSend(nil)
	SubmitMilestone(cross(cur), bid, 0, "sha256:deadbeef")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	OpenDispute(cross(cur), bid, 0, "Disagreement on scope")

	// 1-1-1 split across all 3 arbiters -> deterministic 50/50 fallback (500000 builder, 500001 sponsor)
	testing.SetRealm(testing.NewUserRealm(arb1))
	if r := VoteDispute(cross(cur), bid, 0, 1); r != "VOTE_RECORDED" {
		t.Fatalf("unexpected %s", r)
	}
	testing.SetRealm(testing.NewUserRealm(arb2))
	if r := VoteDispute(cross(cur), bid, 0, 2); r != "VOTE_RECORDED" {
		t.Fatalf("unexpected %s", r)
	}
	testing.SetRealm(testing.NewUserRealm(arb3))
	if r := VoteDispute(cross(cur), bid, 0, 3); r != "SPLIT_50_50" {
		t.Fatalf("expected SPLIT_50_50 deadlock fallback, got %s", r)
	}
	if totalLockedUgnot != 0 {
		t.Fatalf("locked must be 0 after deadlock settlement, got %d", totalLockedUgnot)
	}

	// Render routes smoke & content assertions
	home := Render("")
	if !strings.Contains(home, "TavernStream") || !strings.Contains(home, "Deadlock Test") {
		t.Fatalf("home render missing expected content")
	}
	bDetail := Render("bounty/1")
	if !strings.Contains(bDetail, "SPLIT_50_50") || !strings.Contains(bDetail, "Single Delivery") {
		t.Fatalf("bounty detail render missing verdict/title")
	}
	acct := Render("account/" + sponsor.String())
	if !strings.Contains(acct, "Deadlock Test") {
		t.Fatalf("account render missing sponsor bounty")
	}
}

func TestSecurityIsUserCallAndAuthGuards(cur realm, t *testing.T) {
	resetState()
	sponsor := testutils.TestAddress("sec_sponsor")
	recipient := testutils.TestAddress("sec_recipient")
	attacker := testutils.TestAddress("sec_attacker")

	// Non-EOA (intermediate code realm) call to CreateStream must abort to block OriginSend spoofing.
	coins := chain.Coins{{Denom: DenomUgnot, Amount: 5_000_000}}
	testing.IssueCoins(sponsor, coins)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/proxy"))
	testing.SetOriginSend(coins)
	uassert.AbortsWithMessage(t, cur, "tavernstream: only direct user calls (maketx call) accepted", func() {
		CreateStream(cross(cur), recipient, "Spoofed Stream", 0, 100, true)
	})

	// Legitimate stream creation
	setupUserCallWithCoins(cur, sponsor, 5_000_000)
	sid := CreateStream(cross(cur), recipient, "Audited Stream", 0, 100, true)
	testing.SkipHeights(4)

	// Random attacker cannot claim or cancel
	testing.SetRealm(testing.NewUserRealm(attacker))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "tavernstream: only recipient or sponsor may claim", func() {
		ClaimStream(cross(cur), sid)
	})
	uassert.AbortsWithMessage(t, cur, "tavernstream: only sponsor may cancel stream", func() {
		CancelStream(cross(cur), sid)
	})
	// Recipient cannot cancel sponsor's stream
	testing.SetRealm(testing.NewUserRealm(recipient))
	uassert.AbortsWithMessage(t, cur, "tavernstream: only sponsor may cancel stream", func() {
		CancelStream(cross(cur), sid)
	})
}
