package questboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/escrowmath"
)

const pkgPath = "gno.land/r/g1fj4pjzetfm9u6earr8n2739pgnlmssvr9grhy2/questboard"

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

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUGNOT, 2_000_000)))
	qid := CreateQuest(cross(cur), "Build Indexer CLI", "Deliver a working Gno event indexer CLI with tests", "https://github.com/example/spec", string(arbiter), 500, 100)
	if qid != 1 || totalEscrowed != 2_000_000 {
		t.Fatalf("unexpected quest state: qid=%d tvl=%d", qid, totalEscrowed)
	}

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	sid := SubmitWork(cross(cur), qid, "https://github.com/example/indexer/pull/1", "a7733435cf40429e3b35c36072769df2052b80f1", "Implemented CLI and 100% tests")
	if sid != 1 {
		t.Fatalf("expected submission ID 1, got %d", sid)
	}

	assertPanics(t, "non-creator approve", func() {
		ApproveAndPay(cross(cur), qid, sid)
	})

	ro := banker.NewReadonlyBanker()
	bobBefore := ro.GetCoin(bob, DenomUGNOT)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	ApproveAndPay(cross(cur), qid, sid)

	if ro.GetCoin(bob, DenomUGNOT)-bobBefore != 2_000_000 {
		t.Fatalf("expected bob +2000000 ugnot")
	}
	if totalEscrowed != 0 || totalSettledVol != 2_000_000 {
		t.Fatalf("accounting mismatch: tvl=%d settled=%d", totalEscrowed, totalSettledVol)
	}

	assertPanics(t, "double payout", func() {
		ApproveAndPay(cross(cur), qid, sid)
	})

	// Verify root-relative gnoweb links & clickable URLs
	home := Render("")
	if !strings.Contains(home, realmWebPath+":quest/1") || !strings.Contains(home, realmWebPath+":leaderboard") {
		t.Fatalf("expected root-relative gnoweb links in home render: %s", home)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "[https://github.com/example/spec](https://github.com/example/spec)") || !strings.Contains(detail, "(WINNER)") {
		t.Fatalf("expected clickable URLs and WINNER badge in detail render: %s", detail)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, realmWebPath+":user/"+string(bob)) {
		t.Fatalf("expected root-relative user link in leaderboard: %s", lb)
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

	OpenDispute(cross(cur), qid, sid, "Creator unresponsive after partial milestone delivery")
	if questByID[qid].Status != escrowmath.StatusDisputed {
		t.Fatalf("expected DISPUTED")
	}

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanics(t, "non-arbiter resolve", func() {
		ResolveDispute(cross(cur), qid, 0, "trying to self-resolve")
	})

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoin(alice, DenomUGNOT)
	bobBefore := ro.GetCoin(bob, DenomUGNOT)
	arbBefore := ro.GetCoin(arbiter, DenomUGNOT)

	testing.SetOriginCaller(arbiter)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), qid, 6000, "Partial milestone verified; 60/40 split after 5% arbitration fee")

	if ro.GetCoin(bob, DenomUGNOT)-bobBefore != 570_000 {
		t.Fatalf("worker payout mismatch")
	}
	if ro.GetCoin(alice, DenomUGNOT)-aliceBefore != 380_000 {
		t.Fatalf("creator refund mismatch")
	}
	if ro.GetCoin(arbiter, DenomUGNOT)-arbBefore != 50_000 {
		t.Fatalf("arbiter fee mismatch")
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

	assertPanics(t, "premature timeout refund", func() {
		ClaimTimeoutRefund(cross(cur), qid)
	})

	testing.SkipHeights(11)
	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoin(alice, DenomUGNOT)

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	ClaimTimeoutRefund(cross(cur), qid)

	if ro.GetCoin(alice, DenomUGNOT)-aliceBefore != 500_000 {
		t.Fatalf("expected full 500000 refund to alice")
	}
	if questByID[qid].Status != escrowmath.StatusRefunded {
		t.Fatalf("expected REFUNDED")
	}
}
