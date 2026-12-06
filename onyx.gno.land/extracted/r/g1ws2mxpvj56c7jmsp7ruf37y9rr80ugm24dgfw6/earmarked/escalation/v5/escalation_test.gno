package escalation

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5"
)

const proof = "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"

func TestTiersAndAntiSplittingExposure(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	requester := chain.PackageAddress("requester")
	petty := chain.PackageAddress("petty")
	finance := chain.PackageAddress("finance")
	r1, r2, r3 := chain.PackageAddress("r1"), chain.PackageAddress("r2"), chain.PackageAddress("r3")
	payeeA, payeeB := chain.PackageAddress("payee-a"), chain.PackageAddress("payee-b")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Ops matrix", "", 0, 50, 300, 40, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 2000000, 1000000, false)

	// Configuration validations.
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 0, 300000) }),
		"limits require 0 < petty limit < standard limit")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 300000, 300000) }),
		"limits require 0 < petty limit < standard limit")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, requester, finance, csv(r1, r2, r3), 2, 100000, 300000) }),
		"requester cannot be the petty approver")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, requester, csv(r1, r2, r3), 2, 100000, 300000) }),
		"requester cannot be the finance officer")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, petty, csv(r1, r2, r3), 2, 100000, 300000) }),
		"petty approver and finance officer must be distinct")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, requester, r3), 2, 100000, 300000) }),
		"requester cannot be a reviewer")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, finance, r3), 2, 100000, 300000) }),
		"finance officer cannot be a reviewer")
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r1, r3), 2, 100000, 300000) }),
		"reviewers must be distinct")

	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 2000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	path := number(id) + "/" + lane
	renderHas(t, Render(path), "Approval matrix", "1 · Petty", "2 · Standard", "3 · Major", "Anti-splitting rule", "$help&func=Submit")

	// Tier 1: 100,000 <= PettyLimit (100,000).
	testing.SetOriginCaller(requester)
	wantAbort(t, revive(func() { Submit(cross(cur), id, lane, petty, 50000, 20, proof, "Self petty") }),
		"petty approver cannot be the recipient")
	item1, _ := Submit(cross(cur), id, lane, payeeA, 100000, 20, proof, "First invoice")
	req1 := GetRequest(id, lane, item1)
	if req1.Tier != 1 || req1.Exposure != 100000 || GetExposure(id, lane, payeeA) != 100000 {
		t.Fatalf("unexpected tier 1 request: %+v", req1)
	}
	testing.SetOriginCaller(finance)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item1, req1.Evidence, true) }),
		"only the petty approver can decide tier 1 requests")
	testing.SetOriginCaller(petty)
	if Review(cross(cur), id, lane, item1, req1.Evidence, true) != treasury.Approved {
		t.Fatal("petty approver must approve tier 1")
	}

	// Anti-splitting: second 100,000 to SAME payeeA has exposure 200,000 -> Tier 2!
	testing.SetOriginCaller(requester)
	item2, _ := Submit(cross(cur), id, lane, payeeA, 100000, 20, proof, "Second split invoice")
	req2 := GetRequest(id, lane, item2)
	if req2.Tier != 2 || req2.Exposure != 200000 || GetExposure(id, lane, payeeA) != 200000 {
		t.Fatalf("anti-splitting did not escalate to tier 2: %+v", req2)
	}
	renderHas(t, Render(path+"/"+number(item2)), "Tier 2 because this recipient already has 100,000 filed this period")
	testing.SetOriginCaller(petty)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item2, req2.Evidence, true) }),
		"only the finance officer can decide tier 2 requests")
	testing.SetOriginCaller(finance)
	if Review(cross(cur), id, lane, item2, req2.Evidence, true) != treasury.Approved {
		t.Fatal("finance officer must approve tier 2")
	}

	// Anti-splitting: third 150,000 to SAME payeeA has exposure 350,000 > StandardLimit -> Tier 3!
	testing.SetOriginCaller(requester)
	item3, _ := Submit(cross(cur), id, lane, payeeA, 150000, 20, proof, "Third split invoice")
	req3 := GetRequest(id, lane, item3)
	if req3.Tier != 3 || req3.Exposure != 350000 || GetExposure(id, lane, payeeA) != 350000 {
		t.Fatalf("anti-splitting did not escalate to tier 3: %+v", req3)
	}
	// Tier 3 needs BOTH finance officer AND reviewer quorum.
	testing.SetOriginCaller(r1)
	if Review(cross(cur), id, lane, item3, req3.Evidence, true) != treasury.Reserved {
		t.Fatal("one reviewer vote must keep tier 3 reserved")
	}
	testing.SetOriginCaller(r2)
	if Review(cross(cur), id, lane, item3, req3.Evidence, true) != treasury.Reserved {
		t.Fatal("reviewer quorum without finance officer must still remain reserved")
	}
	testing.SetOriginCaller(finance)
	if Review(cross(cur), id, lane, item3, req3.Evidence, true) != treasury.Approved {
		t.Fatal("finance officer approval after reviewer quorum must approve tier 3")
	}

	// Rejected and canceled requests drop exposure; expired requests keep exposure.
	testing.SetOriginCaller(requester)
	canceled, _ := Submit(cross(cur), id, lane, payeeB, 250000, 20, proof, "Will cancel")
	if GetExposure(id, lane, payeeB) != 250000 {
		t.Fatal("exposure did not record payeeB")
	}
	Cancel(cross(cur), id, lane, canceled)
	if GetExposure(id, lane, payeeB) != 0 {
		t.Fatalf("cancel must reduce exposure, got %d", GetExposure(id, lane, payeeB))
	}
	rejected, _ := Submit(cross(cur), id, lane, payeeB, 250000, 20, proof, "Will reject")
	testing.SetOriginCaller(finance)
	if Review(cross(cur), id, lane, rejected, GetRequest(id, lane, rejected).Evidence, false) != treasury.Rejected {
		t.Fatal("tier 2 reject failed")
	}
	if GetExposure(id, lane, payeeB) != 0 {
		t.Fatalf("reject must reduce exposure, got %d", GetExposure(id, lane, payeeB))
	}
	testing.SetOriginCaller(requester)
	expiring, _ := Submit(cross(cur), id, lane, payeeB, 100000, 5, proof, "Will expire")
	testing.SetHeight(105)
	testing.SetOriginCaller(r3)
	treasury.Expire(cross(cur), id, lane, expiring)
	if GetExposure(id, lane, payeeB) != 100000 {
		t.Fatalf("expired request must stay counted in exposure, got %d", GetExposure(id, lane, payeeB))
	}

	// Next period resets exposure to 0.
	testing.SetHeight(150)
	if GetExposure(id, lane, payeeA) != 0 || GetExposure(id, lane, payeeB) != 0 {
		t.Fatal("new period must start with zero exposure")
	}
}

func TestPartialApprovalDeadlockConflictsAndLimitsTimelock(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	requester := chain.PackageAddress("requester")
	petty := chain.PackageAddress("petty")
	finance := chain.PackageAddress("finance")
	r1, r2, r3 := chain.PackageAddress("r1"), chain.PackageAddress("r2"), chain.PackageAddress("r3")
	payee := chain.PackageAddress("payee")
	observer := chain.PackageAddress("observer")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Timelocked matrix", "", 0, 100, 300, 40, 10)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 2000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	// Partial approval in Tier 1.
	testing.SetOriginCaller(requester)
	t1, _ := Submit(cross(cur), id, lane, payee, 80000, 30, proof, "Petty partial")
	e1 := GetRequest(id, lane, t1).Evidence
	testing.SetOriginCaller(petty)
	if ReviewPartial(cross(cur), id, lane, t1, e1, 50000, "Receipts only cover 50k") != treasury.Approved {
		t.Fatal("tier 1 partial failed")
	}
	if v := GetRequest(id, lane, t1); v.ApprovedAmount != 50000 || v.Reservation.Amount != 50000 || v.Reservation.Requested != 80000 {
		t.Fatalf("unexpected tier 1 partial view: %+v", v)
	}

	// Partial approval in Tier 2.
	testing.SetOriginCaller(requester)
	t2, _ := Submit(cross(cur), id, lane, payee, 120000, 30, proof, "Standard partial")
	e2 := GetRequest(id, lane, t2).Evidence
	testing.SetOriginCaller(finance)
	if ReviewPartial(cross(cur), id, lane, t2, e2, 90000, "Discount applied") != treasury.Approved {
		t.Fatal("tier 2 partial failed")
	}
	if v := GetRequest(id, lane, t2); v.ApprovedAmount != 90000 || v.FinanceVote != treasury.Approved || v.Reservation.Amount != 90000 {
		t.Fatalf("unexpected tier 2 partial view: %+v", v)
	}

	// Partial approval in Tier 3: finance calls ReviewPartial first -> stays reserved -> reviewers complete quorum -> ApprovePartial executes.
	testing.SetOriginCaller(requester)
	t3, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Major partial")
	e3 := GetRequest(id, lane, t3).Evidence
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { ReviewPartial(cross(cur), id, lane, t3, e3, 300000, "Reviewer cannot set partial") }),
		"only the finance officer can partially approve tier 3 requests")
	testing.SetOriginCaller(finance)
	if ReviewPartial(cross(cur), id, lane, t3, e3, 300000, "Approved phase 1 only") != treasury.Reserved {
		t.Fatal("tier 3 partial by finance must wait for reviewer quorum")
	}
	testing.SetOriginCaller(requester)
	wantAbort(t, revive(func() { Cancel(cross(cur), id, lane, t3) }), "request can only be canceled before a vote")
	testing.SetOriginCaller(r1)
	if Review(cross(cur), id, lane, t3, e3, true) != treasury.Reserved {
		t.Fatal("single reviewer should not finish quorum")
	}
	testing.SetOriginCaller(r2)
	if Review(cross(cur), id, lane, t3, e3, true) != treasury.Approved {
		t.Fatal("second reviewer must execute the partial approval")
	}
	if v := GetRequest(id, lane, t3); v.ApprovedAmount != 300000 || v.Reason != "Approved phase 1 only" ||
		v.Reservation.Amount != 300000 || v.Reservation.Requested != 400000 {
		t.Fatalf("unexpected tier 3 partial view: %+v", v)
	}
	if treasury.GetLanePeriodUsage(id, lane, 0) != 440000 {
		t.Fatalf("period usage after 3 partial approvals got %d, want 440000", treasury.GetLanePeriodUsage(id, lane, 0))
	}

	// Tier 3 conflict & deadlock release: r3 is the recipient, r1 approves, r2 rejects -> deadlocked!
	testing.SetOriginCaller(requester)
	dead, _ := Submit(cross(cur), id, lane, r3, 350000, 30, proof, "Reviewer recipient")
	ed := GetRequest(id, lane, dead).Evidence
	testing.SetOriginCaller(r3)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, dead, ed, true) }),
		"recipient cannot review their own request")
	testing.SetOriginCaller(r1)
	if Review(cross(cur), id, lane, dead, ed, true) != treasury.Reserved {
		t.Fatal("r1 vote should leave reserved")
	}
	testing.SetOriginCaller(r2)
	if Review(cross(cur), id, lane, dead, ed, false) != treasury.Rejected {
		t.Fatal("split among last two eligible reviewers must release deadlock")
	}
	if GetExposure(id, lane, r3) != 0 {
		t.Fatal("deadlock release must clear filed exposure")
	}

	// Rotation-induced deadlock resolved permissionlessly via ResolveDeadlock.
	testing.SetOriginCaller(requester)
	rotItem, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Rotate to deadlock")
	er := GetRequest(id, lane, rotItem).Evidence
	testing.SetOriginCaller(r1)
	Review(cross(cur), id, lane, rotItem, er, true)
	testing.SetOriginCaller(r2)
	Review(cross(cur), id, lane, rotItem, er, false)
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, payee), 2)
	testing.SetOriginCaller(observer)
	ResolveDeadlock(cross(cur), id, lane, rotItem)
	if GetRequest(id, lane, rotItem).Reservation.Status != treasury.Rejected {
		t.Fatal("ResolveDeadlock must reject the deadlocked request")
	}

	// Limits timelock: QueueLimits -> timelocked before ETA -> ExecuteLimits at ETA; existing requests keep their tier.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2)
	eta := QueueLimits(cross(cur), id, lane, 50000, 150000)
	if eta != 110 {
		t.Fatalf("limits eta got %d, want 110", eta)
	}
	CancelPendingLimits(cross(cur), id, lane)
	if GetLimits(id, lane).PendingETA != 0 {
		t.Fatal("CancelPendingLimits must clear PendingETA")
	}
	QueueLimits(cross(cur), id, lane, 50000, 150000)
	// Submit a 80,000 request to observer BEFORE limits take effect -> Tier 1 under old 100,000 limit!
	testing.SetOriginCaller(requester)
	beforeChange, _ := Submit(cross(cur), id, lane, observer, 80000, 30, proof, "Filed before limit drop")
	if GetRequest(id, lane, beforeChange).Tier != 1 {
		t.Fatal("request filed before limit execution must use current limits")
	}
	testing.SetOriginCaller(observer)
	testing.SetHeight(109)
	wantAbort(t, revive(func() { ExecuteLimits(cross(cur), id, lane) }), "limits change is timelocked until block 110")
	testing.SetHeight(110)
	ExecuteLimits(cross(cur), id, lane)
	if lim := GetLimits(id, lane); lim.PettyLimit != 50000 || lim.StandardLimit != 150000 || lim.PendingETA != 0 {
		t.Fatalf("limits did not update: %+v", lim)
	}
	// Request filed before change keeps its tier 1!
	testing.SetOriginCaller(petty)
	if Review(cross(cur), id, lane, beforeChange, GetRequest(id, lane, beforeChange).Evidence, true) != treasury.Approved {
		t.Fatal("request must keep the tier it was filed under")
	}
}

func TestNoDoubleVoteAcrossFinanceAndReviewerRotation(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor-b1")
	requester := chain.PackageAddress("requester-b1")
	petty := chain.PackageAddress("petty-b1")
	finance := chain.PackageAddress("finance-b1")
	finance2 := chain.PackageAddress("finance2-b1")
	r1, r2, r3, r4 := chain.PackageAddress("r1-b1"), chain.PackageAddress("r2-b1"), chain.PackageAddress("r3-b1"), chain.PackageAddress("r4-b1")
	payee := chain.PackageAddress("payee-b1")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Double vote test", "", 0, 1000, 5000, 40, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 5000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	// Finance officer votes via Review, then is rotated into a reviewer seat: cannot vote again.
	testing.SetOriginCaller(requester)
	item1, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Finance then reviewer")
	ev1 := GetRequest(id, lane, item1).Evidence
	testing.SetOriginCaller(finance)
	if Review(cross(cur), id, lane, item1, ev1, true) != treasury.Reserved {
		t.Fatal("finance approval must wait for reviewer quorum")
	}
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance2, csv(r1, r2, finance), 2)
	testing.SetOriginCaller(finance)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item1, ev1, true) }),
		"reviewer already voted")

	// Finance officer votes via ReviewPartial, then is rotated into a reviewer seat: cannot vote again.
	testing.SetOriginCaller(requester)
	item2, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Partial finance then reviewer")
	ev2 := GetRequest(id, lane, item2).Evidence
	testing.SetOriginCaller(finance2)
	if ReviewPartial(cross(cur), id, lane, item2, ev2, 350000, "Phase 1") != treasury.Reserved {
		t.Fatal("tier 3 partial approval must wait for reviewer quorum")
	}
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, finance2), 2)
	testing.SetOriginCaller(finance2)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item2, ev2, true) }),
		"reviewer already voted")

	// Reviewer votes first, then is rotated into finance officer: cannot cast finance vote or partial approval.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	item3, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Reviewer then finance")
	ev3 := GetRequest(id, lane, item3).Evidence
	testing.SetOriginCaller(r1)
	if Review(cross(cur), id, lane, item3, ev3, true) != treasury.Reserved {
		t.Fatal("single reviewer vote must keep request reserved")
	}
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, r1, csv(r4, r2, r3), 2)
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item3, ev3, true) }),
		"actor already voted on this request")
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, item3, ev3, false) }),
		"actor already voted on this request")
	wantAbort(t, revive(func() { ReviewPartial(cross(cur), id, lane, item3, ev3, 350000, "Trim") }),
		"actor already voted on this request")
}

func TestRotateRolesPreservesReviewerCountAndQuorum(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor-b2")
	requester := chain.PackageAddress("requester-b2")
	petty := chain.PackageAddress("petty-b2")
	finance := chain.PackageAddress("finance-b2")
	r1, r2, r3, r4 := chain.PackageAddress("r1-b2"), chain.PackageAddress("r2-b2"), chain.PackageAddress("r3-b2"), chain.PackageAddress("r4-b2")
	const lane = "ops"
	const lane4 = "major"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Rotation bounds", "", 0, 1000, 5000, 40, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	treasury.AddPolicy(cross(cur), id, lane4, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	Configure(cross(cur), id, lane4, requester, petty, finance, csv(r1, r2, r3, r4), 3, 100000, 300000)

	// Shrinking or growing the reviewer list is rejected.
	wantAbort(t, revive(func() { RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2), 2) }),
		"rotation must keep the reviewer count and quorum")
	wantAbort(t, revive(func() { RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3, r4), 2) }),
		"rotation must keep the reviewer count and quorum")
	// Raising or lowering quorum is rejected.
	wantAbort(t, revive(func() { RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 3) }),
		"rotation must keep the reviewer count and quorum")
	wantAbort(t, revive(func() { RotateRoles(cross(cur), id, lane4, requester, petty, finance, csv(r1, r2, r3, r4), 2) }),
		"rotation must keep the reviewer count and quorum")

	// Replacing reviewer seats while keeping count and quorum still succeeds.
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r4, r2, r3), 2)
	roles := GetRoles(id, lane)
	if len(roles.Reviewers) != 3 || roles.Quorum != 2 || roles.Reviewers[0] != r4 {
		t.Fatalf("unexpected rotated roles: %+v", roles)
	}
}

func TestConflictedFinanceOfficerDeadlockRelease(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor-b3")
	requester := chain.PackageAddress("requester-b3")
	requester2 := chain.PackageAddress("requester2-b3")
	petty := chain.PackageAddress("petty-b3")
	finance := chain.PackageAddress("finance-b3")
	r1, r2, r3, r4 := chain.PackageAddress("r1-b3"), chain.PackageAddress("r2-b3"), chain.PackageAddress("r3-b3"), chain.PackageAddress("r4-b3")
	payee := chain.PackageAddress("payee-b3")
	observer := chain.PackageAddress("observer-b3")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Conflicted finance deadlock", "", 0, 1000, 5000, 40, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 5000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	// Case 1: Finance officer rotated to recipient after two reviewer approvals (rejections cannot reach quorum).
	testing.SetOriginCaller(requester)
	item1, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Finance rotated to recipient")
	ev1 := GetRequest(id, lane, item1).Evidence
	testing.SetOriginCaller(r1)
	Review(cross(cur), id, lane, item1, ev1, true)
	testing.SetOriginCaller(r2)
	Review(cross(cur), id, lane, item1, ev1, true)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { ResolveDeadlock(cross(cur), id, lane, item1) }), "request can still reach quorum")

	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, payee, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(observer)
	ResolveDeadlock(cross(cur), id, lane, item1)
	if GetRequest(id, lane, item1).Reservation.Status != treasury.Rejected {
		t.Fatal("ResolveDeadlock must release request when finance officer is the recipient and rejections cannot reach quorum")
	}
	if GetExposure(id, lane, payee) != 0 {
		t.Fatalf("deadlock release must clear exposure, got %d", GetExposure(id, lane, payee))
	}

	// Case 2: Finance officer rotated to submitter while reviewers split; once rejection quorum becomes impossible, Review releases deadlock.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	item2, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Finance rotated to submitter")
	ev2 := GetRequest(id, lane, item2).Evidence
	testing.SetOriginCaller(r1)
	Review(cross(cur), id, lane, item2, ev2, true)
	testing.SetOriginCaller(r2)
	Review(cross(cur), id, lane, item2, ev2, false)
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester2, petty, requester, csv(r1, r2, r3), 2)
	// r3 can still cast the second rejection, so not deadlocked yet.
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { ResolveDeadlock(cross(cur), id, lane, item2) }), "request can still reach quorum")
	// r3 approves: now approvals=2, rejections=1, remaining=0, and finance officer is conflicted -> deadlocked immediately!
	testing.SetOriginCaller(r3)
	if Review(cross(cur), id, lane, item2, ev2, true) != treasury.Rejected {
		t.Fatal("final reviewer vote with conflicted finance officer must release deadlock")
	}

	// Case 3: Finance officer rotated to someone who already voted as a reviewer.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	item3, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Finance rotated to prior reviewer")
	ev3 := GetRequest(id, lane, item3).Evidence
	testing.SetOriginCaller(r1)
	Review(cross(cur), id, lane, item3, ev3, true)
	testing.SetOriginCaller(r2)
	Review(cross(cur), id, lane, item3, ev3, true)
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, r1, csv(r4, r2, r3), 2)
	testing.SetOriginCaller(observer)
	ResolveDeadlock(cross(cur), id, lane, item3)
	if GetRequest(id, lane, item3).Reservation.Status != treasury.Rejected {
		t.Fatal("ResolveDeadlock must release request when finance officer already voted as reviewer")
	}

	// Case 4: If finance already approved before rotation, rotating FinanceOfficer to recipient does not deadlock approval.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	item4, _ := Submit(cross(cur), id, lane, payee, 400000, 30, proof, "Finance already approved")
	ev4 := GetRequest(id, lane, item4).Evidence
	testing.SetOriginCaller(finance)
	Review(cross(cur), id, lane, item4, ev4, true)
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester, petty, payee, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { ResolveDeadlock(cross(cur), id, lane, item4) }), "request can still reach quorum")
	testing.SetOriginCaller(r1)
	Review(cross(cur), id, lane, item4, ev4, true)
	testing.SetOriginCaller(r2)
	if Review(cross(cur), id, lane, item4, ev4, true) != treasury.Approved {
		t.Fatal("existing finance approval must still allow reviewer quorum to approve")
	}
}

func TestQueuedLimitsInvalidatedAfterSponsorTransfer(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor-b4")
	nextSponsor := chain.PackageAddress("next-sponsor-b4")
	requester := chain.PackageAddress("requester-b4")
	petty := chain.PackageAddress("petty-b4")
	finance := chain.PackageAddress("finance-b4")
	r1, r2, r3 := chain.PackageAddress("r1-b4"), chain.PackageAddress("r2-b4"), chain.PackageAddress("r3-b4")
	observer := chain.PackageAddress("observer-b4")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Sponsor transfer limits", "", 0, 1000, 5000, 40, 10)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 5000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	// Outgoing sponsor queues a limits change.
	testing.SetOriginCaller(sponsor)
	eta := QueueLimits(cross(cur), id, lane, 50000, 150000)
	if eta != 110 {
		t.Fatalf("eta got %d, want 110", eta)
	}

	// Sponsorship transfers before execution.
	treasury.ProposeSponsorTransfer(cross(cur), id, nextSponsor)
	testing.SetOriginCaller(nextSponsor)
	treasury.AcceptSponsorTransfer(cross(cur), id)

	// Once ETA arrives, the stale pending limits from the previous sponsor cannot be executed.
	testing.SetHeight(110)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { ExecuteLimits(cross(cur), id, lane) }),
		"pending limits were queued by a previous sponsor")
	if lim := GetLimits(id, lane); lim.PettyLimit != 100000 || lim.StandardLimit != 300000 {
		t.Fatalf("limits should remain unchanged after blocked execution: %+v", lim)
	}

	// New sponsor can cancel and queue their own limits change and execute it at ETA.
	testing.SetOriginCaller(nextSponsor)
	CancelPendingLimits(cross(cur), id, lane)
	eta2 := QueueLimits(cross(cur), id, lane, 60000, 200000)
	if eta2 != 120 {
		t.Fatalf("new eta got %d, want 120", eta2)
	}
	testing.SetHeight(120)
	testing.SetOriginCaller(observer)
	ExecuteLimits(cross(cur), id, lane)
	if lim := GetLimits(id, lane); lim.PettyLimit != 60000 || lim.StandardLimit != 200000 || lim.PendingETA != 0 {
		t.Fatalf("new sponsor limits did not execute: %+v", lim)
	}
}

func TestRotatedSubmitterCannotReviewOwnRequest(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor-b5")
	requester := chain.PackageAddress("requester-b5")
	requester2 := chain.PackageAddress("requester2-b5")
	petty := chain.PackageAddress("petty-b5")
	finance := chain.PackageAddress("finance-b5")
	r1, r2, r3 := chain.PackageAddress("r1-b5"), chain.PackageAddress("r2-b5"), chain.PackageAddress("r3-b5")
	payee1, payee2, payee3 := chain.PackageAddress("payee1-b5"), chain.PackageAddress("payee2-b5"), chain.PackageAddress("payee3-b5")
	const lane = "ops"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Submitter self review", "", 0, 1000, 5000, 40, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 5000000, 2000000, false)
	Configure(cross(cur), id, lane, requester, petty, finance, csv(r1, r2, r3), 2, 100000, 300000)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 5000000}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	// Submitter files tier 1, tier 2, and tier 3 requests.
	testing.SetOriginCaller(requester)
	t1, _ := Submit(cross(cur), id, lane, payee1, 80000, 30, proof, "Tier 1 own")
	ev1 := GetRequest(id, lane, t1).Evidence
	t2, _ := Submit(cross(cur), id, lane, payee2, 200000, 30, proof, "Tier 2 own")
	ev2 := GetRequest(id, lane, t2).Evidence
	t3, _ := Submit(cross(cur), id, lane, payee3, 400000, 30, proof, "Tier 3 own")
	ev3 := GetRequest(id, lane, t3).Evidence

	// Rotate submitter into PettyApprover: cannot review or partially approve own tier 1 request.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester2, requester, finance, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, t1, ev1, true) }),
		"requester cannot review their own request")
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, t1, ev1, false) }),
		"requester cannot review their own request")
	wantAbort(t, revive(func() { ReviewPartial(cross(cur), id, lane, t1, ev1, 50000, "Partial") }),
		"requester cannot review their own request")

	// Rotate submitter into FinanceOfficer: cannot review or partially approve own tier 2 or tier 3 request.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester2, petty, requester, csv(r1, r2, r3), 2)
	testing.SetOriginCaller(requester)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, t2, ev2, true) }),
		"requester cannot review their own request")
	wantAbort(t, revive(func() { ReviewPartial(cross(cur), id, lane, t2, ev2, 150000, "Partial") }),
		"requester cannot review their own request")
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, t3, ev3, true) }),
		"requester cannot review their own request")
	wantAbort(t, revive(func() { ReviewPartial(cross(cur), id, lane, t3, ev3, 350000, "Partial") }),
		"requester cannot review their own request")

	// Rotate submitter into a reviewer seat: cannot vote on own tier 3 request, and does not count toward remaining.
	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, requester2, petty, finance, csv(r1, r2, requester), 2)
	testing.SetOriginCaller(requester)
	wantAbort(t, revive(func() { Review(cross(cur), id, lane, t3, ev3, true) }),
		"requester cannot review their own request")
	// r1 approves, r2 rejects -> submitter seat does not count toward remaining, so tier 3 deadlocks immediately!
	testing.SetOriginCaller(r1)
	if Review(cross(cur), id, lane, t3, ev3, true) != treasury.Reserved {
		t.Fatal("first reviewer vote must leave request reserved")
	}
	testing.SetOriginCaller(r2)
	if Review(cross(cur), id, lane, t3, ev3, false) != treasury.Rejected {
		t.Fatal("split with submitter in last seat must release deadlock because submitter is ineligible")
	}
}

func csv(addrs ...address) string {
	parts := make([]string, len(addrs))
	for i, a := range addrs {
		parts[i] = string(a)
	}
	return strings.Join(parts, ",")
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
			t.Errorf("render missing %q", part)
		}
	}
}
