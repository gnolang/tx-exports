package bench

import (
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

const (
	hashDesc  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	hashPlanA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	hashPlanB = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
)

func ugnot(n int64) chain.Coins {
	return chain.Coins{{Denom: UgnotDenom, Amount: n}}
}

func testAddr(name string) address {
	return chain.PackageAddress("gno.land/r/benchtest/" + name)
}

func resetState() {
	jobs = nil
	bids = nil
	bidsByJob = nil
	workRecords = nil
	workIDsByAddress = nil
	bidIDsByAddress = nil
	jobIDs = nil
	nextJobID = 0
	nextBidID = 0
	stats = nil
	profiles = nil
	userProfiles = nil
	profileAddresses = nil
	threadAnchors = nil
}

// expectPanic runs fn and fails unless it panics. A crossing function panic
// cannot be caught with defer/recover because the VM routes it to a realm
// boundary; revive() is the test-mode mechanism for that. Every call site must
// panic before mutating state, because revive does not roll back writes.
func expectPanic(t *testing.T, name string, fn func()) {
	ex := revive(fn)
	if ex == nil {
		t.Fatalf("%s: expected panic", name)
	}
}

func balanceAt(t *testing.T, rlm realm, addr address) int64 {
	_ = rlm
	b := banker.NewReadonlyBanker()
	return b.GetCoin(addr, UgnotDenom)
}

// assertAccounting checks the docs/BENCH.md section 8 invariants that this
// slice can reach.
func assertAccounting(t *testing.T, rlm realm, realmAddr address) {
	balance := balanceAt(t, rlm, realmAddr)

	var required int64
	for _, id := range jobIDs {
		job := jobs[id]
		if job == nil {
			t.Fatalf("job %d referenced by index is missing", id)
		}
		switch job.State {
		case JobOpen, JobAssigned, JobSubmitted, JobDisputed:
			required += job.Escrow
		}
		if job.State == JobCompleted && workRecords[id] == nil {
			t.Fatalf("completed job %d has no work record", id)
		}
	}

	for _, bid := range bids {
		if bid.State == BidActive {
			required += bid.Bond
			continue
		}
		if bid.State == BidAccepted {
			job := jobs[bid.JobID]
			if job != nil && isCustodyJobState(job.State) {
				required += bid.Bond
			}
		}
	}

	if balance < required {
		t.Fatalf("balance %d < required custody %d", balance, required)
	}
}

func TestPostJobValidation(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(20000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))

	expectPanic(t, "empty title", func() {
		PostJob(cross(cur), "", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "long title", func() {
		PostJob(cross(cur), strings.Repeat("x", MaxTitleLen+1), hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "empty description hash", func() {
		PostJob(cross(cur), "Build X", "", "development", "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "bad description hash", func() {
		PostJob(cross(cur), "Build X", "abc", "development", "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "long skills", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", strings.Repeat("x", MaxSkillsLen+1), 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "long category", func() {
		PostJob(cross(cur), "Build X", hashDesc, strings.Repeat("x", MaxCategoryLen+1), "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "invalid utf8 category", func() {
		PostJob(cross(cur), "Build X", hashDesc, "\xff", "go", 20000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "zero budget", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 0, 10, 100, 5, arbiter)
	})
	expectPanic(t, "zero bid window", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 0, 100, 5, arbiter)
	})
	expectPanic(t, "oversized window", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, MaxWindowBlocks+1, 100, 5, arbiter)
	})
	expectPanic(t, "zero arbiter", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, address(""))
	})
	expectPanic(t, "arbiter is client", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, client)
	})

	testing.SetOriginSend(ugnot(19999999))
	expectPanic(t, "wrong payment", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	})

	// A published code realm is not a direct user call, even if it forwards a
	// transaction envelope. PostJob must refuse it.
	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/benchtest/attacker"))
	expectPanic(t, "post from code realm", func() {
		PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	})

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	id := PostJob(cross(cur), "Build X", hashDesc, "development", "go,gno", 20000000, 10, 100, 5, arbiter)
	if id != 1 {
		t.Fatalf("expected job id 1, got %d", id)
	}
	job := jobs[id]
	if job.State != JobOpen {
		t.Fatalf("expected open, got %s", jobStateName(job.State))
	}
	if job.Escrow != 20000000 {
		t.Fatalf("expected escrow 20000000, got %d", job.Escrow)
	}
	if job.BidDeadlineHeight != 20 {
		t.Fatalf("expected bid deadline 20, got %d", job.BidDeadlineHeight)
	}
	if job.Client != client {
		t.Fatalf("client mismatch")
	}
	assertAccounting(t, cur, benchAddr)
}

func TestPostAndCancel(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")

	// escrow plus two minimum bonds
	testing.IssueCoins(benchAddr, ugnot(22000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1000000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bidA := SubmitBid(cross(cur), jobID, 9000000, hashPlanA)

	testing.SetOriginSend(ugnot(1000000))
	testing.SetRealm(testing.NewUserRealm(fb))
	bidB := SubmitBid(cross(cur), jobID, 9500000, hashPlanB)

	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "non-client cancel", func() {
		CancelJob(cross(cur), jobID)
	})

	testing.SetRealm(testing.NewUserRealm(client))
	CancelJob(cross(cur), jobID)

	job := jobs[jobID]
	if job.State != JobCancelled {
		t.Fatalf("expected cancelled, got %s", jobStateName(job.State))
	}
	if job.Escrow != 0 {
		t.Fatalf("expected escrow 0, got %d", job.Escrow)
	}
	if bids[bidA].State != BidRejected {
		t.Fatalf("expected bid A rejected, got %s", bidStateName(bids[bidA].State))
	}
	if bids[bidB].State != BidRejected {
		t.Fatalf("expected bid B rejected, got %s", bidStateName(bids[bidB].State))
	}

	if got := balanceAt(t, cur, client); got != 20000000 {
		t.Fatalf("client refund %d != 20000000", got)
	}
	if got := balanceAt(t, cur, fa); got != 1000000 {
		t.Fatalf("freelancer A refund %d != 1000000", got)
	}
	if got := balanceAt(t, cur, fb); got != 1000000 {
		t.Fatalf("freelancer B refund %d != 1000000", got)
	}
	if got := balanceAt(t, cur, benchAddr); got != 0 {
		t.Fatalf("realm residue %d != 0", got)
	}
	assertAccounting(t, cur, benchAddr)

	expectPanic(t, "double cancel", func() {
		CancelJob(cross(cur), jobID)
	})

	testing.SetOriginSend(ugnot(1000000))
	testing.SetRealm(testing.NewUserRealm(fb))
	expectPanic(t, "bid on cancelled job", func() {
		SubmitBid(cross(cur), jobID, 9000000, hashPlanA)
	})
}

func TestBidValidation(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	arbiter := testAddr("arbiter")

	testing.IssueCoins(benchAddr, ugnot(25000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1700000))
	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "wrong bond", func() {
		SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	})

	// A published code realm is not a direct user call.
	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/benchtest/attacker"))
	expectPanic(t, "bid from code realm", func() {
		SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	})

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "client self bid", func() {
		SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	})

	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "missing job", func() {
		SubmitBid(cross(cur), 999, 18000000, hashPlanA)
	})

	testing.SetHeight(20)
	testing.SetOriginSend(ugnot(1800000))
	expectPanic(t, "bid after deadline", func() {
		SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	})

	testing.SetHeight(15)
	testing.SetOriginSend(ugnot(2000000))
	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "bid above budget", func() {
		SubmitBid(cross(cur), jobID, 20000001, hashPlanA)
	})

	testing.SetOriginSend(ugnot(1800000))
	bidA := SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	if bids[bidA].Bond != 1800000 {
		t.Fatalf("bond %d != 1800000", bids[bidA].Bond)
	}

	testing.SetOriginSend(ugnot(1800000))
	expectPanic(t, "duplicate active bid", func() {
		SubmitBid(cross(cur), jobID, 18000000, hashPlanB)
	})

	testing.SetOriginSend(ugnot(1800000))
	expectPanic(t, "bad plan hash", func() {
		SubmitBid(cross(cur), jobID, 18000000, "not-a-hash")
	})
	assertAccounting(t, cur, benchAddr)
}

func TestWithdrawBid(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(23400000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bidA := SubmitBid(cross(cur), jobID, 18000000, hashPlanA)

	WithdrawBid(cross(cur), bidA)
	if bids[bidA].State != BidWithdrawn {
		t.Fatalf("expected withdrawn, got %s", bidStateName(bids[bidA].State))
	}
	if got := balanceAt(t, cur, fa); got != 1800000 {
		t.Fatalf("bond refund %d != 1800000", got)
	}
	assertAccounting(t, cur, benchAddr)

	expectPanic(t, "double withdraw", func() {
		WithdrawBid(cross(cur), bidA)
	})

	testing.SetOriginSend(ugnot(1600000))
	testing.SetRealm(testing.NewUserRealm(fb))
	bidB := SubmitBid(cross(cur), jobID, 16000000, hashPlanB)

	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "non-owner withdraw", func() {
		WithdrawBid(cross(cur), bidB)
	})

	testing.SetRealm(testing.NewUserRealm(fb))
	WithdrawBid(cross(cur), bidB)
	if got := balanceAt(t, cur, fb); got != 1600000 {
		t.Fatalf("bond refund %d != 1600000", got)
	}
	assertAccounting(t, cur, benchAddr)
}

func TestAcceptBid(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(23400000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bidA := SubmitBid(cross(cur), jobID, 18000000, hashPlanA)

	testing.SetOriginSend(ugnot(1600000))
	testing.SetRealm(testing.NewUserRealm(fb))
	bidB := SubmitBid(cross(cur), jobID, 16000000, hashPlanB)

	testing.SetHeight(20)
	testing.SetRealm(testing.NewUserRealm(client))
	AcceptBid(cross(cur), jobID, bidA)

	job := jobs[jobID]
	if job.State != JobAssigned {
		t.Fatalf("expected assigned, got %s", jobStateName(job.State))
	}
	if job.AcceptedBidID != bidA {
		t.Fatalf("accepted bid %d != %d", job.AcceptedBidID, bidA)
	}
	if job.DeliveryDeadline != 120 {
		t.Fatalf("delivery deadline %d != 120", job.DeliveryDeadline)
	}
	if bids[bidA].State != BidAccepted {
		t.Fatalf("winner state %s", bidStateName(bids[bidA].State))
	}
	if bids[bidB].State != BidRejected {
		t.Fatalf("loser state %s", bidStateName(bids[bidB].State))
	}
	if got := balanceAt(t, cur, fb); got != 1600000 {
		t.Fatalf("loser refund %d != 1600000", got)
	}
	if got := balanceAt(t, cur, fa); got != 0 {
		t.Fatalf("winner balance %d != 0", got)
	}
	if got := balanceAt(t, cur, benchAddr); got != 21800000 {
		t.Fatalf("realm custody %d != 21800000", got)
	}
	assertAccounting(t, cur, benchAddr)

	expectPanic(t, "double accept", func() {
		AcceptBid(cross(cur), jobID, bidA)
	})

	testing.SetRealm(testing.NewUserRealm(fa))
	expectPanic(t, "withdraw after accept", func() {
		WithdrawBid(cross(cur), bidA)
	})
}

func TestAcceptAuthorizationAndConflict(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(45000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	job1 := PostJob(cross(cur), "Job one", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bid1 := SubmitBid(cross(cur), job1, 18000000, hashPlanA)

	testing.SetRealm(testing.NewUserRealm(fb))
	expectPanic(t, "non-client accept", func() {
		AcceptBid(cross(cur), job1, bid1)
	})

	// A job whose arbiter is the only bidder must reject acceptance.
	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	job2 := PostJob(cross(cur), "Conflicted", hashDesc, "development", "go", 20000000, 10, 100, 5, fa)

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bid2 := SubmitBid(cross(cur), job2, 18000000, hashPlanA)

	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "arbiter conflict", func() {
		AcceptBid(cross(cur), job2, bid2)
	})
	if jobs[job2].State != JobOpen {
		t.Fatalf("conflicting accept changed job state to %s", jobStateName(jobs[job2].State))
	}
	if bids[bid2].State != BidActive {
		t.Fatalf("conflicting accept changed bid state to %s", bidStateName(bids[bid2].State))
	}

	expectPanic(t, "foreign job bid", func() {
		AcceptBid(cross(cur), job1, bid2)
	})

	// A withdrawn bid cannot be accepted.
	testing.SetRealm(testing.NewUserRealm(fa))
	WithdrawBid(cross(cur), bid1)
	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "withdrawn bid accept", func() {
		AcceptBid(cross(cur), job1, bid1)
	})
	assertAccounting(t, cur, benchAddr)
}

func TestViews(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(50)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(43400000))

	testing.SetOriginSend(ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(client))
	job1 := PostJob(cross(cur), "One", hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)
	testing.SetOriginSend(ugnot(10000000))
	PostJob(cross(cur), "Two", hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)
	testing.SetOriginSend(ugnot(20000000))
	job3 := PostJob(cross(cur), "Three", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	SubmitBid(cross(cur), job3, 18000000, hashPlanA)
	testing.SetOriginSend(ugnot(1600000))
	testing.SetRealm(testing.NewUserRealm(fb))
	SubmitBid(cross(cur), job3, 16000000, hashPlanB)

	one := JobJSON(job1)
	if !strings.Contains(one, "\"id\":1") || !strings.Contains(one, "\"state\":\"open\"") ||
		!strings.Contains(one, "\"category\":\"development\"") {
		t.Fatalf("JobJSON: %s", one)
	}
	if !strings.Contains(JobJSON(999), "job not found") {
		t.Fatalf("missing JobJSON should be bounded")
	}

	page := JobsJSON(0, 2)
	if !strings.Contains(page, "\"total\":3") || !strings.Contains(page, "\"limit\":2") {
		t.Fatalf("JobsJSON metadata: %s", page)
	}
	if !strings.Contains(page, "\"id\":3") || !strings.Contains(page, "\"id\":2") {
		t.Fatalf("JobsJSON newest first: %s", page)
	}
	if strings.Contains(page, "\"id\":1") {
		t.Fatalf("JobsJSON page too large: %s", page)
	}
	if !strings.Contains(JobsJSON(99, 10), "\"jobs\":[]") {
		t.Fatalf("out of range offset must be empty")
	}
	if !strings.Contains(JobsJSON(-1, 10), "\"jobs\":[]") {
		t.Fatalf("negative offset must be empty")
	}
	if !strings.Contains(JobsJSON(0, 0), "\"limit\":1") {
		t.Fatalf("zero limit must clamp up to 1")
	}
	if !strings.Contains(JobsJSON(0, 1000), "\"limit\":100") {
		t.Fatalf("oversized limit must clamp down to 100")
	}

	bids := BidsJSON(job3, 0, 1)
	if !strings.Contains(bids, "\"total\":2") || !strings.Contains(bids, "\"limit\":1") {
		t.Fatalf("BidsJSON metadata: %s", bids)
	}
	if !strings.Contains(bids, "\"jobID\":3") {
		t.Fatalf("BidsJSON job id: %s", bids)
	}
	if !strings.Contains(BidsJSON(job3, 5, 10), "\"bids\":[]") {
		t.Fatalf("out of range bid offset must be empty")
	}

	byAddress := BidsByAddressJSON(fa, 0, 10)
	if !strings.Contains(byAddress, "\"total\":1") ||
		!strings.Contains(byAddress, "\"freelancer\":\""+fa.String()+"\"") {
		t.Fatalf("BidsByAddressJSON: %s", byAddress)
	}
	if !strings.Contains(BidsByAddressJSON(fb, 0, 10), "\"freelancer\":\""+fb.String()+"\"") {
		t.Fatalf("BidsByAddressJSON for fb")
	}
	if !strings.Contains(BidsByAddressJSON(testAddr("nobody"), 0, 10), "\"bids\":[]") {
		t.Fatalf("BidsByAddressJSON for an address without bids must be empty")
	}

	profile := ProfileJSON(client, 0, 10)
	if !strings.Contains(profile, "\"total\":0") || !strings.Contains(profile, "\"records\":[]") {
		t.Fatalf("empty ProfileJSON: %s", profile)
	}

	statsJSON := StatsJSON()
	if !strings.Contains(statsJSON, "\"jobsPosted\":3") ||
		!strings.Contains(statsJSON, "\"jobsCompleted\":0") {
		t.Fatalf("StatsJSON: %s", statsJSON)
	}
	if page := Render("/"); !strings.Contains(page, "# Bench") || !strings.Contains(page, "One") {
		t.Fatalf("Render board: %s", page)
	}
	assertAccounting(t, cur, benchAddr)
}

// TestBidCapIgnoresWithdrawnBids proves the per-job bid cap cannot be
// exhausted by bidding and withdrawing: withdrawn bids leave the job list.
func TestBidCapIgnoresWithdrawnBids(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(10000000+MinBond))

	testing.SetOriginSend(ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Churn", hashDesc, "development", "go", 10000000, 1000, 100, 5, arbiter)

	griefer := testAddr("griefer")
	for i := 0; i < MaxBidsPerJob; i++ {
		// Model the bond arriving with the bid, then being refunded.
		testing.IssueCoins(benchAddr, ugnot(MinBond))
		testing.SetOriginSend(ugnot(MinBond))
		testing.SetRealm(testing.NewUserRealm(griefer))
		bidID := SubmitBid(cross(cur), jobID, 1000000, hashPlanA)
		WithdrawBid(cross(cur), bidID)
		if got := len(bidsByJob[jobID]); got != 0 {
			t.Fatalf("withdrawn bid remains after cycle %d: %d", i, got)
		}
	}

	testing.IssueCoins(benchAddr, ugnot(MinBond))
	testing.SetOriginSend(ugnot(MinBond))
	testing.SetRealm(testing.NewUserRealm(testAddr("real-bidder")))
	SubmitBid(cross(cur), jobID, 2000000, hashPlanA)
	assertAccounting(t, cur, benchAddr)
}

// TestBidLimitAndLateAccept covers two pre-deploy decisions: a hard cap on
// bids per job (bounds storage and the AcceptBid refund loop) and accepting a
// bid after the bid deadline (the deadline gates new bids, not selection).
func TestBidLimitAndLateAccept(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(10000000+MaxBidsPerJob*MinBond))

	testing.SetOriginSend(ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Busy job", hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)

	for i := 0; i < MaxBidsPerJob; i++ {
		testing.SetOriginSend(ugnot(MinBond))
		testing.SetRealm(testing.NewUserRealm(testAddr("bidder-" + strconv.Itoa(i))))
		SubmitBid(cross(cur), jobID, int64(1000000+i), hashPlanA)
	}
	if got := len(bidsByJob[jobID]); got != MaxBidsPerJob {
		t.Fatalf("bid count %d != %d", got, MaxBidsPerJob)
	}

	testing.SetOriginSend(ugnot(MinBond))
	testing.SetRealm(testing.NewUserRealm(testAddr("one-too-many")))
	expectPanic(t, "bid limit", func() {
		SubmitBid(cross(cur), jobID, 1000000, hashPlanA)
	})

	// The bid deadline was height 20. Accepting at 25 still works.
	testing.SetHeight(25)
	testing.SetRealm(testing.NewUserRealm(client))
	AcceptBid(cross(cur), jobID, 1)
	if jobs[jobID].State != JobAssigned {
		t.Fatalf("state %s", jobStateName(jobs[jobID].State))
	}
	assertAccounting(t, cur, benchAddr)
}
