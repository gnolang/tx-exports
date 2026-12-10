package bench

import (
	"strings"
	"testing"
)

const (
	hashWork   = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
	hashReason = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
)

// fixture is the common client/one-freelancer/arbiter setup for the delivery
// and dispute tests.
type fixture struct {
	benchAddr address
	client    address
	fa        address
	fb        address
	arbiter   address
	jobID     int
	bidID     int
}

// newAssigned posts a job, accepts a bid from fa, and leaves the job Assigned
// at height 10.
func newAssigned(cur realm, t *testing.T, budget, amount, deliveryWindow, reviewWindow int64) fixture {
	f := fixture{
		benchAddr: cur.Address(),
		client:    testAddr("client"),
		fa:        testAddr("freelancer-a"),
		fb:        testAddr("freelancer-b"),
		arbiter:   testAddr("arbiter"),
	}
	resetState()
	testing.SetHeight(10)

	bond := bondFor(amount)
	testing.IssueCoins(f.benchAddr, ugnot(budget+bond))

	testing.SetOriginSend(ugnot(budget))
	testing.SetRealm(testing.NewUserRealm(f.client))
	f.jobID = PostJob(cross(cur), "Build X", hashDesc, "development", "go", budget, 10, deliveryWindow, reviewWindow, f.arbiter)

	testing.SetOriginSend(ugnot(bond))
	testing.SetRealm(testing.NewUserRealm(f.fa))
	f.bidID = SubmitBid(cross(cur), f.jobID, amount, hashPlanA)

	testing.SetRealm(testing.NewUserRealm(f.client))
	AcceptBid(cross(cur), f.jobID, f.bidID)
	return f
}

// submitWork submits the fixture deliverable as fa.
func (f fixture) submitWork(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(f.fa))
	SubmitWork(cross(cur), f.jobID, hashWork)
}

// rejectWork rejects the submitted fixture as the client.
func (f fixture) rejectWork(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(f.client))
	RejectWork(cross(cur), f.jobID, hashReason)
}

func TestSubmitWork(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetHeight(20)
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "wrong submitter", func() {
		SubmitWork(cross(cur), f.jobID, hashWork)
	})

	testing.SetRealm(testing.NewUserRealm(f.fa))
	expectPanic(t, "empty deliverable", func() {
		SubmitWork(cross(cur), f.jobID, "")
	})
	expectPanic(t, "short deliverable", func() {
		SubmitWork(cross(cur), f.jobID, "abc")
	})

	SubmitWork(cross(cur), f.jobID, hashWork)
	job := jobs[f.jobID]
	if job.State != JobSubmitted {
		t.Fatalf("state %s", jobStateName(job.State))
	}
	if job.SubmittedHeight != 20 {
		t.Fatalf("submitted height %d", job.SubmittedHeight)
	}
	if job.DeliverableHash != hashWork {
		t.Fatalf("deliverable hash %q", job.DeliverableHash)
	}
	if reviewDeadline(job) != 25 {
		t.Fatalf("review deadline %d", reviewDeadline(job))
	}
	if submittedLate(job) {
		t.Fatalf("on-time work marked late")
	}

	expectPanic(t, "double submit", func() {
		SubmitWork(cross(cur), f.jobID, hashWork)
	})
	assertAccounting(t, cur, f.benchAddr)

	// Late work is accepted and recorded.
	f2 := newAssigned(cur, t, 20000000, 18000000, 5, 5)
	testing.SetHeight(20)
	f2.submitWork(cur, t)
	if !submittedLate(jobs[f2.jobID]) {
		t.Fatalf("late work not marked late")
	}
	assertAccounting(t, cur, f2.benchAddr)
}

func TestApproveWork(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "approve before submit", func() {
		ApproveWork(cross(cur), f.jobID)
	})

	testing.SetHeight(20)
	f.submitWork(cur, t)

	testing.SetHeight(25)
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "non-client approve", func() {
		ApproveWork(cross(cur), f.jobID)
	})

	testing.SetRealm(testing.NewUserRealm(f.client))
	ApproveWork(cross(cur), f.jobID)

	job := jobs[f.jobID]
	if job.State != JobCompleted || job.Escrow != 0 {
		t.Fatalf("state %s escrow %d", jobStateName(job.State), job.Escrow)
	}
	if got := balanceAt(t, cur, f.fa); got != 19800000 {
		t.Fatalf("freelancer balance %d != 19800000", got)
	}
	if got := balanceAt(t, cur, f.client); got != 2000000 {
		t.Fatalf("client refund %d != 2000000", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d != 0", got)
	}

	rec := workRecords[f.jobID]
	if rec == nil {
		t.Fatalf("missing work record")
	}
	if rec.Amount != 18000000 || rec.Outcome != "completed" || rec.Late {
		t.Fatalf("record amount %d outcome %q late %v", rec.Amount, rec.Outcome, rec.Late)
	}
	if rec.DeliverableHash != hashWork || rec.CompletedHeight != 25 {
		t.Fatalf("record hash %q height %d", rec.DeliverableHash, rec.CompletedHeight)
	}
	if rec.Client != f.client || rec.Freelancer != f.fa {
		t.Fatalf("record parties mismatch")
	}

	expectPanic(t, "double approve", func() {
		ApproveWork(cross(cur), f.jobID)
	})
	assertAccounting(t, cur, f.benchAddr)
}

func TestApproveWorkFullBudget(cur realm, t *testing.T) {
	// A full-budget bid leaves no escrow remainder; the client send is skipped.
	f := newAssigned(cur, t, 10000000, 10000000, 100, 5)

	testing.SetHeight(20)
	f.submitWork(cur, t)
	testing.SetRealm(testing.NewUserRealm(f.client))
	ApproveWork(cross(cur), f.jobID)

	if got := balanceAt(t, cur, f.fa); got != 11000000 {
		t.Fatalf("freelancer %d != 11000000", got)
	}
	if got := balanceAt(t, cur, f.client); got != 0 {
		t.Fatalf("client %d != 0", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Amount != 10000000 || rec.Outcome != "completed" {
		t.Fatalf("record %#v", rec)
	}
	assertAccounting(t, cur, f.benchAddr)
}

func TestReviewTimeout(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetHeight(20)
	f.submitWork(cur, t)

	testing.SetHeight(24)
	testing.SetRealm(testing.NewUserRealm(f.fa))
	expectPanic(t, "early review timeout", func() {
		ClaimReviewTimeout(cross(cur), f.jobID)
	})

	testing.SetHeight(25)
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "non-freelancer timeout", func() {
		ClaimReviewTimeout(cross(cur), f.jobID)
	})

	// Once the review deadline passes, the client can no longer preempt the
	// freelancer's timeout with a rejection or a dispute.
	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "reject after review deadline", func() {
		RejectWork(cross(cur), f.jobID, hashReason)
	})
	expectPanic(t, "dispute after review deadline", func() {
		RaiseDispute(cross(cur), f.jobID, hashReason)
	})

	testing.SetRealm(testing.NewUserRealm(f.fa))
	ClaimReviewTimeout(cross(cur), f.jobID)

	if jobs[f.jobID].State != JobCompleted {
		t.Fatalf("state %s", jobStateName(jobs[f.jobID].State))
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Outcome != "completed_by_timeout" || rec.Amount != 18000000 {
		t.Fatalf("record %#v", rec)
	}
	if got := balanceAt(t, cur, f.fa); got != 19800000 {
		t.Fatalf("freelancer balance %d", got)
	}
	if got := balanceAt(t, cur, f.client); got != 2000000 {
		t.Fatalf("client refund %d", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}

	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "approve after timeout", func() {
		ApproveWork(cross(cur), f.jobID)
	})
	testing.SetRealm(testing.NewUserRealm(f.fa))
	expectPanic(t, "double timeout", func() {
		ClaimReviewTimeout(cross(cur), f.jobID)
	})
	assertAccounting(t, cur, f.benchAddr)
}

func TestClaimAbandonment(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 10, 5)

	testing.SetHeight(19)
	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "early abandonment", func() {
		ClaimAbandonment(cross(cur), f.jobID)
	})

	testing.SetHeight(20)
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "non-client abandonment", func() {
		ClaimAbandonment(cross(cur), f.jobID)
	})

	testing.SetRealm(testing.NewUserRealm(f.client))
	ClaimAbandonment(cross(cur), f.jobID)

	if jobs[f.jobID].State != JobAbandoned {
		t.Fatalf("state %s", jobStateName(jobs[f.jobID].State))
	}
	if got := balanceAt(t, cur, f.client); got != 21800000 {
		t.Fatalf("client recovery %d != 21800000", got)
	}
	if got := balanceAt(t, cur, f.fa); got != 0 {
		t.Fatalf("freelancer balance %d != 0", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d != 0", got)
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Outcome != "abandoned" || rec.Amount != 0 || rec.Late {
		t.Fatalf("record %#v", rec)
	}

	expectPanic(t, "double abandonment", func() {
		ClaimAbandonment(cross(cur), f.jobID)
	})
	assertAccounting(t, cur, f.benchAddr)

	// Abandonment is not available after the freelancer submits.
	f2 := newAssigned(cur, t, 20000000, 18000000, 10, 5)
	testing.SetHeight(15)
	f2.submitWork(cur, t)
	testing.SetHeight(30)
	testing.SetRealm(testing.NewUserRealm(f2.client))
	expectPanic(t, "abandonment after submit", func() {
		ClaimAbandonment(cross(cur), f2.jobID)
	})
	assertAccounting(t, cur, f2.benchAddr)
}

func TestProfileJSON(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	fb := testAddr("freelancer-b")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(43600000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	job1 := PostJob(cross(cur), "One", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bid1 := SubmitBid(cross(cur), job1, 18000000, hashPlanA)
	testing.SetRealm(testing.NewUserRealm(client))
	AcceptBid(cross(cur), job1, bid1)

	testing.SetOriginSend(ugnot(20000000))
	job2 := PostJob(cross(cur), "Two", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)
	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bid2 := SubmitBid(cross(cur), job2, 18000000, hashPlanB)
	testing.SetRealm(testing.NewUserRealm(client))
	AcceptBid(cross(cur), job2, bid2)

	testing.SetHeight(20)
	testing.SetRealm(testing.NewUserRealm(fa))
	SubmitWork(cross(cur), job1, hashWork)
	testing.SetHeight(21)
	testing.SetRealm(testing.NewUserRealm(client))
	ApproveWork(cross(cur), job1)

	testing.SetHeight(22)
	testing.SetRealm(testing.NewUserRealm(fa))
	SubmitWork(cross(cur), job2, hashWork)
	testing.SetHeight(23)
	testing.SetRealm(testing.NewUserRealm(client))
	ApproveWork(cross(cur), job2)

	page := ProfileJSON(fa, 0, 1)
	if !strings.Contains(page, "\"total\":2") || !strings.Contains(page, "\"limit\":1") {
		t.Fatalf("profile metadata: %s", page)
	}
	if !strings.Contains(page, "\"jobID\":2") || strings.Contains(page, "\"jobID\":1") {
		t.Fatalf("profile newest first: %s", page)
	}
	if !strings.Contains(page, "\"role\":\"freelancer\"") || !strings.Contains(page, "\"outcome\":\"completed\"") {
		t.Fatalf("profile role/outcome: %s", page)
	}

	if got := ProfileJSON(fa, 1, 10); !strings.Contains(got, "\"jobID\":1") || strings.Contains(got, "\"jobID\":2") {
		t.Fatalf("profile offset: %s", got)
	}
	if got := ProfileJSON(fa, 99, 10); !strings.Contains(got, "\"records\":[]") {
		t.Fatalf("profile out of range: %s", got)
	}
	if got := ProfileJSON(fb, 0, 10); !strings.Contains(got, "\"total\":0") {
		t.Fatalf("unrelated profile: %s", got)
	}
	clientPage := ProfileJSON(client, 0, 10)
	if !strings.Contains(clientPage, "\"total\":2") || !strings.Contains(clientPage, "\"role\":\"client\"") {
		t.Fatalf("client profile: %s", clientPage)
	}

	one := JobJSON(job1)
	if !strings.Contains(one, "\"submittedHeight\":20") ||
		!strings.Contains(one, "\"reviewDeadline\":25") ||
		!strings.Contains(one, "\"deliverableHash\":\""+hashWork+"\"") {
		t.Fatalf("JobJSON delivery fields: %s", one)
	}

	if got := balanceAt(t, cur, fa); got != 39600000 {
		t.Fatalf("freelancer total %d", got)
	}
	if got := balanceAt(t, cur, client); got != 4000000 {
		t.Fatalf("client refunds %d", got)
	}
	if got := balanceAt(t, cur, benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}
	assertAccounting(t, cur, benchAddr)
}
