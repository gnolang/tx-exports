package questvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/escrowmath"
)

const pkgPath = "gno.land/r/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/questvault"

var (
	alice   = chain.PackageAddress("gno.land/r/test/alice")
	bob     = chain.PackageAddress("gno.land/r/test/bob")
	arbiter = chain.PackageAddress("gno.land/r/test/arbiter")
)

func resetState() {
	nextQuestID = 1
	nextSubmissionID = 1
	quests = nil
	questByID = make(map[uint64]*Quest)
	userStats = make(map[address]*UserStats)
	userOrder = nil
	totalEscrowed = 0
	totalSettledVol = 0
	totalRefundedVol = 0
}

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic for %s, but did not panic", label)
	}
}

func TestHappyPathEscrowAndPayout(cur realm, t *testing.T) {
	resetState()
	realmAddr := chain.PackageAddress(pkgPath)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUGNOT, 5_000_000)))

	// Creator funds quest #1 with 2,000,000 ugnot
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUGNOT, 2_000_000)))
	qid := CreateQuest(cross(cur), "Build Indexer CLI", "Deliver a working Gno event indexer CLI with tests", "https://github.com/example/spec", string(arbiter), 500, 100)
	if qid != 1 || totalEscrowed != 2_000_000 {
		t.Fatalf("unexpected quest state: qid=%d tvl=%d", qid, totalEscrowed)
	}

	// Worker submits proof of work
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	sid := SubmitWork(cross(cur), qid, "https://github.com/example/indexer/pull/1", "a7733435cf40429e3b35c36072769df2052b80f1", "Implemented CLI and 100% tests")
	if sid != 1 {
		t.Fatalf("expected submission ID 1, got %d", sid)
	}

	// Non-creator cannot approve
	assertPanics(t, "non-creator approve", func() {
		ApproveAndPay(cross(cur), qid, sid)
	})

	// Creator approves and pays worker
	ro := banker.NewReadonlyBanker()
	bobBefore := ro.GetCoin(bob, DenomUGNOT)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	ApproveAndPay(cross(cur), qid, sid)

	bobAfter := ro.GetCoin(bob, DenomUGNOT)
	if bobAfter-bobBefore != 2_000_000 {
		t.Fatalf("expected bob +2000000 ugnot, got +%d", bobAfter-bobBefore)
	}
	if totalEscrowed != 0 || totalSettledVol != 2_000_000 {
		t.Fatalf("accounting mismatch: tvl=%d settled=%d", totalEscrowed, totalSettledVol)
	}
	if questByID[qid].Status != escrowmath.StatusSettled {
		t.Fatalf("expected SETTLED, got %s", questByID[qid].Status)
	}

	// Double-payout must panic
	assertPanics(t, "double payout", func() {
		ApproveAndPay(cross(cur), qid, sid)
	})

	// Verify Render routes
	home := Render("")
	if !strings.Contains(home, "Build Indexer CLI") || !strings.Contains(home, "SETTLED") {
		t.Fatalf("unexpected home render: %s", home)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "(WINNER)") || !strings.Contains(detail, "a7733435cf40429e3b35c36072769df2052b80f1") {
		t.Fatalf("unexpected detail render: %s", detail)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, string(bob)) {
		t.Fatalf("expected bob in leaderboard")
	}
}

func TestDisputeAndArbiterSplit(cur realm, t *testing.T) {
	resetState()
	realmAddr := chain.PackageAddress(pkgPath)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUGNOT, 1_000_000)))

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUGNOT, 1_000_000)))
	qid := CreateQuest(cross(cur), "Audit Smart Contract", "Complete security review of escrowmath", "", string(arbiter), 500, 200)

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	sid := SubmitWork(cross(cur), qid, "https://github.com/example/audit/blob/main/report.md", "deadbeef123456", "Delivered partial audit findings")

	// Bob opens dispute
	OpenDispute(cross(cur), qid, sid, "Creator unresponsive after partial milestone delivery")
	if questByID[qid].Status != escrowmath.StatusDisputed {
		t.Fatalf("expected DISPUTED")
	}

	// Non-arbiter cannot resolve dispute
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanics(t, "non-arbiter resolve", func() {
		ResolveDispute(cross(cur), qid, 0, "trying to self-resolve")
	})

	// Arbiter splits: 5% fee (50,000), remaining 950,000 split 60% worker (570,000) / 40% creator (380,000)
	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoin(alice, DenomUGNOT)
	bobBefore := ro.GetCoin(bob, DenomUGNOT)
	arbBefore := ro.GetCoin(arbiter, DenomUGNOT)

	testing.SetOriginCaller(arbiter)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), qid, 6000, "Partial milestone verified; 60/40 split after 5% arbitration fee")

	if ro.GetCoin(bob, DenomUGNOT)-bobBefore != 570_000 {
		t.Fatalf("worker payout mismatch: got %d", ro.GetCoin(bob, DenomUGNOT)-bobBefore)
	}
	if ro.GetCoin(alice, DenomUGNOT)-aliceBefore != 380_000 {
		t.Fatalf("creator refund mismatch: got %d", ro.GetCoin(alice, DenomUGNOT)-aliceBefore)
	}
	if ro.GetCoin(arbiter, DenomUGNOT)-arbBefore != 50_000 {
		t.Fatalf("arbiter fee mismatch: got %d", ro.GetCoin(arbiter, DenomUGNOT)-arbBefore)
	}
	if totalEscrowed != 0 {
		t.Fatalf("expected 0 escrowed after dispute resolution, got %d", totalEscrowed)
	}
}

func TestTimeoutRefundSafety(cur realm, t *testing.T) {
	resetState()
	realmAddr := chain.PackageAddress(pkgPath)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUGNOT, 500_000)))

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUGNOT, 500_000)))
	qid := CreateQuest(cross(cur), "Short Horizon Task", "Complete task within 10 blocks", "", "", 0, 10)

	// Premature refund must panic
	assertPanics(t, "premature timeout refund", func() {
		ClaimTimeoutRefund(cross(cur), qid)
	})

	// Advance chain height past deadline
	testing.SkipHeights(11)

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoin(alice, DenomUGNOT)

	// Even a third party (bob) can trigger permissionless timeout refund to alice
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	ClaimTimeoutRefund(cross(cur), qid)

	if ro.GetCoin(alice, DenomUGNOT)-aliceBefore != 500_000 {
		t.Fatalf("expected full 500000 refund to alice")
	}
	if questByID[qid].Status != escrowmath.StatusRefunded {
		t.Fatalf("expected REFUNDED, got %s", questByID[qid].Status)
	}
}
