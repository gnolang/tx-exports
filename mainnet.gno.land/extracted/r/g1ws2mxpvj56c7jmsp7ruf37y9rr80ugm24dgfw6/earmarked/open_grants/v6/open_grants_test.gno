// Tests for the open grants lane: applications, partial approvals, refusals and expiry.
package open_grants

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const proof = "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"

func TestCommitteeDecidesOpenApplications(cur realm, t *testing.T) {
	sponsor, observer := chain.PackageAddress("sponsor"), chain.PackageAddress("observer")
	r1, r2, r3 := chain.PackageAddress("reviewer-1"), chain.PackageAddress("reviewer-2"), chain.PackageAddress("reviewer-3")
	alice, bob, carol := chain.PackageAddress("alice"), chain.PackageAddress("bob"), chain.PackageAddress("carol")
	const lane = "grants"
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Open micro-grants", "", 0, 100, 500, 50, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 100000, 40000, false)
	committee := string(r1) + "," + string(r2) + "," + string(r3)

	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, committee, 2, 2, 20) }),
		"only the program sponsor can configure open grants")
	testing.SetOriginCaller(sponsor)
	for _, bad := range []struct {
		csv     string
		quorum  int
		maxOpen int
		hold    int64
		want    string
	}{
		{"", 1, 2, 20, "open grants needs 1 to 7 reviewers and a quorum of 1 to the reviewer count"},
		{committee, 0, 2, 20, "open grants needs 1 to 7 reviewers and a quorum of 1 to the reviewer count"},
		{committee, 4, 2, 20, "open grants needs 1 to 7 reviewers and a quorum of 1 to the reviewer count"},
		{committee + ",a,b,c,d,e", 2, 2, 20, "open grants needs 1 to 7 reviewers and a quorum of 1 to the reviewer count"},
		{committee, 2, 0, 20, "max open applications must be 1 to 50"},
		{committee, 2, 51, 20, "max open applications must be 1 to 50"},
		{committee, 2, 2, 0, "review window must be 1 block to the fund's max hold"},
		{committee, 2, 2, 51, "review window must be 1 block to the fund's max hold"},
		{string(r1) + "," + string(r1), 1, 2, 20, "reviewers must be distinct"},
		{string(r1) + ",g1bad", 1, 2, 20, "invalid Gno address"},
	} {
		wantAbort(t, revive(func() { Configure(cross(cur), id, lane, bad.csv, bad.quorum, bad.maxOpen, bad.hold) }), bad.want)
	}
	Configure(cross(cur), id, lane, committee, 2, 2, 20)
	if got := GetCommittee(id, lane); got.Quorum != 2 || got.MaxOpen != 2 || got.MaxHoldBlocks != 20 ||
		len(got.Reviewers) != 3 || got.Reviewers[2] != r3 || got.Lane != lane {
		t.Fatalf("unexpected committee: %+v", got)
	}
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	treasury.Open(cross(cur), id)
	testing.IssueCoins(chain.PackageAddress(treasuryPath), chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	testing.SetOriginSend(nil)
	path := ":" + number(id) + "/" + lane
	renderHas(t, Render(path), "# Open grants · Open micro-grants", "2 of 3", "**Open** 0 of 2", "up to 20 blocks",
		"$help&func=Apply", "Reviewer 3")
	renderHas(t, Render(""), "Fund "+number(id)+" · grants")

	// Anyone applies for themselves, within the lane's limits.
	testing.SetOriginCaller(alice)
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 30000, 21, proof, "") }), "hold exceeds this lane's review window")
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 30000, 0, proof, "") }), "amount must be positive")
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 30000, 10, "bad-proof", "") }), "evidence must be a lowercase SHA-256 digest")
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 50000, 10, proof, "") }), "item cap exceeded")
	first, available := Apply(cross(cur), id, lane, 30000, 10, proof, "Gno.land docs translation")
	if first != 1 || available != 170000 {
		t.Fatalf("apply got item %d, available %d", first, available)
	}
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 1000, 10, proof, "") }), "you already have an open application in this lane")
	testing.SetOriginCaller(bob)
	second, _ := Apply(cross(cur), id, lane, 20000, 10, proof, "Faucet uptime bot")
	testing.SetOriginCaller(carol)
	wantAbort(t, revive(func() { Apply(cross(cur), id, lane, 1000, 10, proof, "") }),
		"this lane already has the maximum number of open applications")
	if open := OpenApplications(id, lane); len(open) != 2 || open[0] != first || open[1] != second ||
		OpenApplicationOf(id, lane, alice) != first || OpenApplicationOf(id, lane, carol) != 0 {
		t.Fatalf("unexpected open applications: %v", open)
	}
	view := GetApplication(id, lane, first)
	if view.Applicant != alice || view.Reservation.Recipient != alice || view.Reservation.Amount != 30000 ||
		view.Evidence != budget.EvidenceCommitment(id, lane, first, proof) || len(view.Votes) != 3 {
		t.Fatalf("unexpected application: %+v", view)
	}
	renderHas(t, Render(path+"/1"), "# Grant application 1", "waiting for review", "Gno.land docs translation",
		"$help&func=Approve", "$help&func=ApprovePartial", "$help&func=Reject", "$help&func=CancelApplication")
	renderHas(t, Render(path), "Waiting for review", "0 of 2 needed", "Recent applications")

	// Reviewers vote; the grant is the smallest amount any approving reviewer agreed to.
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Approve(cross(cur), id, lane, first, view.Evidence) }), "only a committee reviewer can vote")
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Approve(cross(cur), id, lane, first, "wrong") }), "application evidence does not match")
	wantAbort(t, revive(func() { ApprovePartial(cross(cur), id, lane, first, view.Evidence, 0, "x") }),
		"approved amount must be positive and at most the requested amount")
	wantAbort(t, revive(func() { ApprovePartial(cross(cur), id, lane, first, view.Evidence, 30001, "x") }),
		"approved amount must be positive and at most the requested amount")
	wantAbort(t, revive(func() { ApprovePartial(cross(cur), id, lane, first, view.Evidence, 25000, " ") }),
		"a partial approval needs a reason")
	wantAbort(t, revive(func() { ApprovePartial(cross(cur), id, lane, first, view.Evidence, 25000, "bad | reason") }),
		"memo contains a control or unsupported Markdown character")
	if got := ApprovePartial(cross(cur), id, lane, first, view.Evidence, 25000, "Docs only this round"); got != treasury.Reserved {
		t.Fatalf("first vote got %s", got)
	}
	wantAbort(t, revive(func() { Reject(cross(cur), id, lane, first, view.Evidence, "") }), "reviewer already voted")
	testing.SetOriginCaller(alice)
	wantAbort(t, revive(func() { CancelApplication(cross(cur), id, lane, first) }), "application can only be canceled before a vote")
	testing.SetOriginCaller(r2)
	if got := Approve(cross(cur), id, lane, first, view.Evidence); got != treasury.Approved {
		t.Fatalf("quorum vote got %s", got)
	}
	reservation := treasury.GetReservation(id, lane, first)
	if reservation.Status != treasury.Approved || reservation.Amount != 25000 || reservation.Requested != 30000 ||
		reservation.Note != "Docs only this round" {
		t.Fatalf("unexpected partial grant: %+v", reservation)
	}
	wantAbort(t, revive(func() { Approve(cross(cur), id, lane, first, view.Evidence) }), "application is no longer open for review")
	renderHas(t, Render(path+"/1"), "approved in part", "**Granted** 25,000 ugnot", "Docs only this round",
		"| 1 | "+string(r1)+" | Approve | 25,000 ugnot", "| Docs only this round | "+string(r1)+" |",
		"| 2 | "+string(r2)+" | Approve | 30,000 ugnot", "| — | "+string(r2)+" |", "$help&func=Withdraw")
	testing.SetOriginCaller(alice)
	treasury.Withdraw(cross(cur), id, lane, first)
	if balanceOf(alice) != 25000 {
		t.Fatal("the applicant must collect the granted amount")
	}

	// Two rejections reject; a reason is optional.
	evidence := GetApplication(id, lane, second).Evidence
	testing.SetOriginCaller(r1)
	Reject(cross(cur), id, lane, second, evidence, "Out of scope")
	testing.SetOriginCaller(r3)
	if got := Reject(cross(cur), id, lane, second, evidence, ""); got != treasury.Rejected ||
		treasury.GetReservation(id, lane, second).Status != treasury.Rejected {
		t.Fatalf("rejection got %s", got)
	}
	if view := GetApplication(id, lane, second); view.Votes[0] != treasury.Rejected || view.Reasons[0] != "Out of scope" ||
		view.Voters[2] != r3 || view.Amounts[0] != 0 {
		t.Fatalf("unexpected rejected application: %+v", view)
	}

	// A reviewer may apply, but never reviews their own application.
	testing.SetOriginCaller(r1)
	own, _ := Apply(cross(cur), id, lane, 10000, 10, proof, "Reviewer tooling")
	ownEvidence := GetApplication(id, lane, own).Evidence
	wantAbort(t, revive(func() { Approve(cross(cur), id, lane, own, ownEvidence) }), "reviewers cannot review their own application")
	testing.SetOriginCaller(bob)
	wantAbort(t, revive(func() { CancelApplication(cross(cur), id, lane, own) }), "only the applicant can cancel")
	renderHas(t, Render(path+"/"+number(own)), "Applicant · ineligible")
	testing.SetOriginCaller(r1)
	CancelApplication(cross(cur), id, lane, own)
	if treasury.GetReservation(id, lane, own).Status != treasury.Canceled || OpenApplicationOf(id, lane, r1) != 0 {
		t.Fatal("the applicant must be able to cancel before any vote")
	}
}

func TestDeadlocksExpiryAndPruning(cur realm, t *testing.T) {
	sponsor, observer := chain.PackageAddress("sponsor"), chain.PackageAddress("observer")
	r1, r2, r3 := chain.PackageAddress("reviewer-1"), chain.PackageAddress("reviewer-2"), chain.PackageAddress("reviewer-3")
	erin, frank, gina := chain.PackageAddress("erin"), chain.PackageAddress("frank"), chain.PackageAddress("gina")
	testing.SetHeight(1000)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Bounties", "", 0, 100, 500, 50, 0)
	treasury.AddPolicy(cross(cur), id, "grants", realmPath, 100000, 40000, false)
	treasury.AddPolicy(cross(cur), id, "solo", realmPath, 100000, 40000, false)
	Configure(cross(cur), id, "grants", string(r1)+","+string(r2)+","+string(r3), 2, 2, 20)
	Configure(cross(cur), id, "solo", string(r1), 1, 5, 20)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	treasury.Open(cross(cur), id)
	testing.IssueCoins(chain.PackageAddress(treasuryPath), chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	testing.SetOriginSend(nil)
	renderHas(t, Render(":"+number(id)), "# Open grants · Fund "+number(id), "grants", "solo")

	// A designated reviewer can decide alone, but never on their own application.
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Apply(cross(cur), id, "solo", 1000, 10, proof, "") }),
		"applicant leaves too few eligible reviewers for quorum")
	testing.SetOriginCaller(gina)
	solo, _ := Apply(cross(cur), id, "solo", 5000, 10, proof, "")
	testing.SetOriginCaller(r1)
	if got := Approve(cross(cur), id, "solo", solo, GetApplication(id, "solo", solo).Evidence); got != treasury.Approved {
		t.Fatalf("designated reviewer got %s", got)
	}

	// Split votes plus a rotation can leave neither side able to reach quorum.
	testing.SetOriginCaller(erin)
	item, _ := Apply(cross(cur), id, "grants", 10000, 10, proof, "")
	evidence := GetApplication(id, "grants", item).Evidence
	testing.SetOriginCaller(r1)
	Approve(cross(cur), id, "grants", item, evidence)
	testing.SetOriginCaller(r2)
	Reject(cross(cur), id, "grants", item, evidence, "")
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { ResolveDeadlock(cross(cur), id, "grants", item) }), "application can still reach quorum")
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), id, "grants", 2, erin) }), "only the program sponsor can rotate reviewers")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), id, "grants", 3, erin) }), "reviewer index is out of range")
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), id, "grants", 2, r1) }), "reviewers must be distinct")
	RotateReviewer(cross(cur), id, "grants", 2, erin)
	renderHas(t, Render(":"+number(id)+"/grants/"+number(item)), "$help&func=ResolveDeadlock", "Applicant · ineligible")
	testing.SetOriginCaller(observer)
	ResolveDeadlock(cross(cur), id, "grants", item)
	if treasury.GetReservation(id, "grants", item).Status != treasury.Rejected {
		t.Fatal("a deadlock must release the hold")
	}
	testing.SetOriginCaller(sponsor)
	RotateReviewer(cross(cur), id, "grants", 2, r3)

	// Overdue applications never block the next applicant: applying expires them.
	testing.SetOriginCaller(erin)
	stale1, _ := Apply(cross(cur), id, "grants", 10000, 5, proof, "")
	testing.SetOriginCaller(frank)
	stale2, _ := Apply(cross(cur), id, "grants", 10000, 5, proof, "")
	testing.SetHeight(1005)
	renderHas(t, Render(":"+number(id)+"/grants/"+number(stale1)), "review window ended", "$help&func=Expire")
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Approve(cross(cur), id, "grants", stale1, GetApplication(id, "grants", stale1).Evidence) }),
		"application is no longer open for review")
	if len(OpenApplications(id, "grants")) != 0 || OpenApplicationOf(id, "grants", erin) != 0 {
		t.Fatal("overdue applications are not open")
	}
	testing.SetOriginCaller(erin)
	fresh, _ := Apply(cross(cur), id, "grants", 10000, 5, proof, "")
	if treasury.GetReservation(id, "grants", stale1).Status != treasury.Expired ||
		treasury.GetReservation(id, "grants", stale2).Status != treasury.Expired {
		t.Fatal("applying must expire overdue holds")
	}
	testing.SetOriginCaller(erin)
	CancelApplication(cross(cur), id, "grants", fresh)

	// After close the sponsor reclaims the records' storage.
	testing.SetOriginCaller(gina)
	treasury.Withdraw(cross(cur), id, "solo", solo)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { PruneClosed(cross(cur), id, "grants") }), "only the program sponsor can prune open grants")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { PruneClosed(cross(cur), id, "grants") }),
		"pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
	treasury.CloseIssuance(cross(cur), id)
	treasury.FinalizeClose(cross(cur), id)
	if got := PruneClosed(cross(cur), id, "grants"); got != 4 {
		t.Fatalf("pruned %d applications", got)
	}
	if !GetApplication(id, "grants", item).Pruned || OpenApplications(id, "grants") != nil {
		t.Fatal("pruned records must read as pruned")
	}
	renderHas(t, Render(":"+number(id)+"/grants"), "Application records were pruned.")
	renderHas(t, Render(":"+number(id)+"/grants/1"), "Application records were pruned.")
	renderHas(t, Render(":"+number(id)+"/solo/9"), "Application not found.")
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, budget.Denom)
}

func wantAbort(t *testing.T, got any, want string) {
	t.Helper()
	if got != want {
		t.Errorf("abort got %v, want %q", got, want)
	}
}

func renderHas(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, part := range parts {
		if !strings.Contains(page, part) {
			t.Errorf("render missing %q in:\n%s", part, page)
		}
	}
}
