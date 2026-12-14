package bench

import "testing"

func TestRejectWork(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	// Rejecting before any submission is invalid.
	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "reject before submit", func() {
		RejectWork(cross(cur), f.jobID, hashReason)
	})

	testing.SetHeight(20)
	f.submitWork(cur, t)

	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "non-client reject", func() {
		RejectWork(cross(cur), f.jobID, hashReason)
	})

	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "empty reason hash", func() {
		RejectWork(cross(cur), f.jobID, "")
	})
	expectPanic(t, "bad reason hash", func() {
		RejectWork(cross(cur), f.jobID, "abc")
	})

	RejectWork(cross(cur), f.jobID, hashReason)

	job := jobs[f.jobID]
	if job.State != JobDisputed {
		t.Fatalf("state %s", jobStateName(job.State))
	}
	if job.DisputeReasonHash != hashReason {
		t.Fatalf("reason %q", job.DisputeReasonHash)
	}
	if job.DisputeDeadline != 25 {
		t.Fatalf("deadline %d != 25", job.DisputeDeadline)
	}

	expectPanic(t, "double reject", func() {
		RejectWork(cross(cur), f.jobID, hashReason)
	})
	assertAccounting(t, cur, f.benchAddr)
}

func TestRejectWorkThenResolve(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 100)

	testing.SetHeight(20)
	f.submitWork(cur, t)
	testing.SetHeight(21)
	f.rejectWork(cur, t)

	// Reject at height 21 sets the arbiter deadline to 21 + 100.
	if jobs[f.jobID].DisputeDeadline != 121 {
		t.Fatalf("deadline %d != 121", jobs[f.jobID].DisputeDeadline)
	}

	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	ResolveDispute(cross(cur), f.jobID, 6000, false)

	if got := balanceAt(t, cur, f.client); got != 12000000 {
		t.Fatalf("client %d != 12000000", got)
	}
	if got := balanceAt(t, cur, f.fa); got != 9800000 {
		t.Fatalf("freelancer %d != 9800000", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}

	rec := workRecords[f.jobID]
	if rec == nil {
		t.Fatalf("missing work record")
	}
	if rec.Outcome != "disputed" || rec.Amount != 8000000 {
		t.Fatalf("record outcome %q amount %d", rec.Outcome, rec.Amount)
	}
	if rec.DeliverableHash != hashWork || rec.CompletedHeight != 21 {
		t.Fatalf("record hash %q height %d", rec.DeliverableHash, rec.CompletedHeight)
	}
	if rec.Late {
		t.Fatalf("on-time rejected work marked late")
	}

	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	expectPanic(t, "double resolve after reject", func() {
		ResolveDispute(cross(cur), f.jobID, 4000, true)
	})
	assertAccounting(t, cur, f.benchAddr)
}

func TestRaiseDispute(cur realm, t *testing.T) {
	// From Assigned, either party may raise it.
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "unrelated dispute caller", func() {
		RaiseDispute(cross(cur), f.jobID, hashReason)
	})

	testing.SetRealm(testing.NewUserRealm(f.fa))
	expectPanic(t, "empty reason", func() {
		RaiseDispute(cross(cur), f.jobID, "")
	})
	expectPanic(t, "bad reason", func() {
		RaiseDispute(cross(cur), f.jobID, "deadbeef")
	})
	RaiseDispute(cross(cur), f.jobID, hashReason)

	job := jobs[f.jobID]
	if job.State != JobDisputed || job.DisputeDeadline != 15 {
		t.Fatalf("state %s deadline %d", jobStateName(job.State), job.DisputeDeadline)
	}

	testing.SetRealm(testing.NewUserRealm(f.client))
	expectPanic(t, "double raise", func() {
		RaiseDispute(cross(cur), f.jobID, hashReason)
	})
	assertAccounting(t, cur, f.benchAddr)

	// From Submitted, the client may raise it.
	f2 := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(20)
	f2.submitWork(cur, t)

	testing.SetRealm(testing.NewUserRealm(f2.client))
	RaiseDispute(cross(cur), f2.jobID, hashReason)
	if jobs[f2.jobID].State != JobDisputed || jobs[f2.jobID].DisputeDeadline != 25 {
		t.Fatalf("submitted dispute state %s deadline %d", jobStateName(jobs[f2.jobID].State), jobs[f2.jobID].DisputeDeadline)
	}
	assertAccounting(t, cur, f2.benchAddr)

	// A disputed job cannot be disputed again.
	testing.SetHeight(21)
	expectPanic(t, "raise after settle", func() {
		RaiseDispute(cross(cur), f2.jobID, hashReason)
	})
}

func TestResolveDisputeAuthAndDeadline(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetHeight(10)
	testing.SetRealm(testing.NewUserRealm(f.client))
	RaiseDispute(cross(cur), f.jobID, hashReason)

	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "non-arbiter resolve", func() {
		ResolveDispute(cross(cur), f.jobID, 5000, false)
	})

	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	expectPanic(t, "negative bps", func() {
		ResolveDispute(cross(cur), f.jobID, -1, false)
	})
	expectPanic(t, "bps above 10000", func() {
		ResolveDispute(cross(cur), f.jobID, 10001, false)
	})

	// The arbiter window is [raise height, deadline).
	testing.SetHeight(15)
	expectPanic(t, "resolve at deadline", func() {
		ResolveDispute(cross(cur), f.jobID, 5000, false)
	})
	assertAccounting(t, cur, f.benchAddr)

	// The timeout path is legal exactly at the deadline.
	testing.SetRealm(testing.NewUserRealm(f.fb))
	ResolveDisputeTimeout(cross(cur), f.jobID)
	if jobs[f.jobID].State != JobCompleted {
		t.Fatalf("state %s", jobStateName(jobs[f.jobID].State))
	}
	assertAccounting(t, cur, f.benchAddr)

	// No settlement path runs twice.
	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	expectPanic(t, "resolve after timeout", func() {
		ResolveDispute(cross(cur), f.jobID, 5000, false)
	})
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "double timeout", func() {
		ResolveDisputeTimeout(cross(cur), f.jobID)
	})
}

func TestResolveDisputeShares(cur realm, t *testing.T) {
	// 0 bps: the freelancer keeps the whole escrow and the bond.
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(10)
	testing.SetRealm(testing.NewUserRealm(f.client))
	RaiseDispute(cross(cur), f.jobID, hashReason)
	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	ResolveDispute(cross(cur), f.jobID, 0, false)

	if got := balanceAt(t, cur, f.client); got != 0 {
		t.Fatalf("client %d != 0", got)
	}
	if got := balanceAt(t, cur, f.fa); got != 21800000 {
		t.Fatalf("freelancer %d != 21800000", got)
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Outcome != "disputed" || rec.Amount != 20000000 || rec.Late {
		t.Fatalf("record %#v", rec)
	}
	if rec.DeliverableHash != "" {
		t.Fatalf("assigned-dispute record has deliverable %q", rec.DeliverableHash)
	}
	assertAccounting(t, cur, f.benchAddr)
}

func TestResolveDisputeHalfBondToClient(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(10)
	testing.SetRealm(testing.NewUserRealm(f.client))
	RaiseDispute(cross(cur), f.jobID, hashReason)
	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	ResolveDispute(cross(cur), f.jobID, 5000, true)

	if got := balanceAt(t, cur, f.client); got != 11800000 {
		t.Fatalf("client %d != 11800000", got)
	}
	if got := balanceAt(t, cur, f.fa); got != 10000000 {
		t.Fatalf("freelancer %d != 10000000", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Amount != 10000000 || rec.Outcome != "disputed" {
		t.Fatalf("record %#v", rec)
	}
	assertAccounting(t, cur, f.benchAddr)
}

func TestResolveDisputeMaxBudget(cur realm, t *testing.T) {
	// 10000 bps at MaxBudget would overflow a naive escrow*bps product.
	f := newAssigned(cur, t, MaxBudget, MaxBudget, 100, 5)
	testing.SetHeight(10)
	testing.SetRealm(testing.NewUserRealm(f.client))
	RaiseDispute(cross(cur), f.jobID, hashReason)
	testing.SetRealm(testing.NewUserRealm(f.arbiter))
	ResolveDispute(cross(cur), f.jobID, 10000, false)

	if got := balanceAt(t, cur, f.client); got != MaxBudget {
		t.Fatalf("client %d != %d", got, MaxBudget)
	}
	bond := bondFor(MaxBudget)
	if got := balanceAt(t, cur, f.fa); got != bond {
		t.Fatalf("freelancer %d != bond %d", got, bond)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}
	assertAccounting(t, cur, f.benchAddr)
}

func TestResolveDisputeTimeout(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(10)
	testing.SetRealm(testing.NewUserRealm(f.client))
	RaiseDispute(cross(cur), f.jobID, hashReason)

	testing.SetHeight(14)
	testing.SetRealm(testing.NewUserRealm(f.fb))
	expectPanic(t, "early timeout", func() {
		ResolveDisputeTimeout(cross(cur), f.jobID)
	})

	testing.SetHeight(15)
	ResolveDisputeTimeout(cross(cur), f.jobID)

	if got := balanceAt(t, cur, f.client); got != 10000000 {
		t.Fatalf("client %d != 10000000", got)
	}
	if got := balanceAt(t, cur, f.fa); got != 11800000 {
		t.Fatalf("freelancer %d != 11800000", got)
	}
	if got := balanceAt(t, cur, f.benchAddr); got != 0 {
		t.Fatalf("realm residue %d", got)
	}
	rec := workRecords[f.jobID]
	if rec == nil || rec.Outcome != "dispute_timeout" || rec.Amount != 10000000 {
		t.Fatalf("record %#v", rec)
	}
	if jobs[f.jobID].DeliverableHash != "" {
		t.Fatalf("unexpected deliverable hash")
	}
	assertAccounting(t, cur, f.benchAddr)
}

func TestSplitEscrowExact(cur realm, t *testing.T) {
	_ = cur
	cases := []struct {
		escrow int64
		bps    int64
		client int64
	}{
		{20000000, 0, 0},
		{20000000, 3333, 6666000},
		{20000000, 5000, 10000000},
		{20000000, 10000, 20000000},
		{9999, 5000, 4999},
		{1, 10000, 1},
		{MaxBudget, 10000, MaxBudget},
		{MaxBudget, 1, MaxBudget / 10000},
	}
	for _, c := range cases {
		client, freelancer := splitEscrow(c.escrow, c.bps)
		if client != c.client {
			t.Fatalf("splitEscrow(%d, %d) client %d != %d", c.escrow, c.bps, client, c.client)
		}
		if client+freelancer != c.escrow {
			t.Fatalf("splitEscrow(%d, %d) = %d + %d != escrow", c.escrow, c.bps, client, freelancer)
		}
		if client < 0 || freelancer < 0 {
			t.Fatalf("splitEscrow(%d, %d) negative share", c.escrow, c.bps)
		}
	}
}
