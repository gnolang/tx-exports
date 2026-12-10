package escrowdesk

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

var (
	alice    = address("g1alice0000000000000000000000000000000001")
	bob      = address("g1bob000000000000000000000000000000000002")
	carol    = address("g1carol0000000000000000000000000000000003")
	bobStr   = "g1bob000000000000000000000000000000000002"
	carolStr = "g1carol0000000000000000000000000000000003"
	realmPkg = "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/escrowdesk"
)

func resetRealm(creator address) {
	jobs = avl.NewTree()
	nextID = 0
	arbiterAddr = creator
	totalEscrowed = 0
	totalReleased = 0
	totalRefunded = 0
	heldUgnot = 0
	testing.SetHeight(100)
	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(nil)
}

func TestCreateSubmitApprove(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	realmAddr := chain.PackageAddress(realmPkg)

	// Alice creates a funded job assigned to Bob, escrowing 1000 ugnot.
	coins := chain.NewCoins(chain.NewCoin("ugnot", 1000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	id := CreateJob(cross(cur), "Design a logo", "Logo + variants", bobStr, 50, 20)
	if id != 1 {
		t.Fatalf("expected job 1, got %d", id)
	}
	job := mustGetJob(id)
	if job.State != stateFunded || job.Amount != 1000 || heldUgnot != 1000 {
		t.Fatalf("unexpected job: %+v held=%d", job, heldUgnot)
	}
	if job.Poster != alice {
		t.Fatalf("poster should be alice, got %s", job.Poster.String())
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	SubmitWork(cross(cur), id, "proof: ipfs://logo-v1")
	if job.State != stateSubmitted || job.ReviewDeadline != 120 {
		t.Fatalf("unexpected submitted job: %+v", job)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	before := ro.GetCoin(bob, "ugnot")
	ApproveRelease(cross(cur), id)
	if job.State != stateReleased || heldUgnot != 0 {
		t.Fatalf("unexpected released job: %+v held=%d", job, heldUgnot)
	}
	if ro.GetCoin(bob, "ugnot")-before != 1000 {
		t.Fatalf("expected bob +1000, got +%d", ro.GetCoin(bob, "ugnot")-before)
	}
	jsonOut := GetJobJSON(id)
	if !strings.Contains(jsonOut, `"state":"RELEASED"`) || !strings.Contains(jsonOut, `"workerShareBps":10000`) {
		t.Fatalf("unexpected JSON: %s", jsonOut)
	}
}

func TestDisputeSplitByArbiter(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	realmAddr := chain.PackageAddress(realmPkg)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 1000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	id := CreateJob(cross(cur), "Write docs", "", bobStr, 50, 20)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	SubmitWork(cross(cur), id, "proof: docs draft")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	RejectWork(cross(cur), id)

	bobBefore := ro.GetCoin(bob, "ugnot")
	aliceBefore := ro.GetCoin(alice, "ugnot")
	ResolveDispute(cross(cur), id, 4000) // alice is arbiter

	job := mustGetJob(id)
	if job.State != stateReleased || job.WorkerShareBps != 4000 {
		t.Fatalf("unexpected resolved job: %+v", job)
	}
	if ro.GetCoin(bob, "ugnot")-bobBefore != 400 {
		t.Fatalf("expected bob +400, got +%d", ro.GetCoin(bob, "ugnot")-bobBefore)
	}
	if ro.GetCoin(alice, "ugnot")-aliceBefore != 600 {
		t.Fatalf("expected alice +600, got +%d", ro.GetCoin(alice, "ugnot")-aliceBefore)
	}
}

func TestAutoReleaseAndExpiry(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	realmAddr := chain.PackageAddress(realmPkg)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 700))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	id := CreateJob(cross(cur), "API rush job", "", bobStr, 50, 10)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	SubmitWork(cross(cur), id, "proof: shipped")

	testing.SetHeight(111) // review deadline was 110
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	before := ro.GetCoin(bob, "ugnot")
	SettleExpired(cross(cur), id)
	if mustGetJob(id).State != stateReleased {
		t.Fatalf("expected auto-release, got state %d", mustGetJob(id).State)
	}
	if ro.GetCoin(bob, "ugnot")-before != 700 {
		t.Fatalf("expected bob +700, got +%d", ro.GetCoin(bob, "ugnot")-before)
	}

}

func TestExpiryRefund(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	realmAddr := chain.PackageAddress(realmPkg)

	// Unsubmitted work refunds the poster after the submit deadline.
	testing.SetHeight(200)
	coins2 := chain.NewCoins(chain.NewCoin("ugnot", 300))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, coins2)
	testing.SetOriginSend(coins2)
	id2 := CreateJob(cross(cur), "Never delivered", "", bobStr, 10, 10)

	testing.SetHeight(211) // submit deadline was 210
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	aliceBefore := ro.GetCoin(alice, "ugnot")
	SettleExpired(cross(cur), id2)
	if mustGetJob(id2).State != stateExpired {
		t.Fatalf("expected expiry refund, got state %d", mustGetJob(id2).State)
	}
	if ro.GetCoin(alice, "ugnot")-aliceBefore != 300 {
		t.Fatalf("expected alice +300 refund, got +%d", ro.GetCoin(alice, "ugnot")-aliceBefore)
	}

	stats := GetStatsJSON()
	if !strings.Contains(stats, `"totalJobs":1`) || !strings.Contains(stats, `"heldUgnot":0`) {
		t.Fatalf("unexpected stats: %s", stats)
	}
}

func TestOpenBountyClaim(cur realm, t *testing.T) {
	resetRealm(alice)
	realmAddr := chain.PackageAddress(realmPkg)

	coins := chain.NewCoins(chain.NewCoin("ugnot", 500))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	id := CreateJob(cross(cur), "Open bounty", "Anyone can claim", "", 100, 20)
	if mustGetJob(id).State != stateOpen {
		t.Fatalf("expected OPEN, got %d", mustGetJob(id).State)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	ClaimJob(cross(cur), id)
	job := mustGetJob(id)
	if job.State != stateFunded || job.Worker != bob {
		t.Fatalf("unexpected claimed job: %+v", job)
	}

	home := Render("")
	if !strings.Contains(home, "Open bounty") || !strings.Contains(home, "EscrowDesk") {
		t.Fatalf("home render missing job")
	}
	detail := Render("j/1")
	if !strings.Contains(detail, "500") || !strings.Contains(detail, "FUNDED") {
		t.Fatalf("detail render unexpected: %s", detail)
	}
}
