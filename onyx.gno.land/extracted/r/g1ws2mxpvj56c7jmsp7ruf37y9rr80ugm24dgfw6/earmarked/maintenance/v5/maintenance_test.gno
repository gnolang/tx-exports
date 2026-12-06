package maintenance

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5"
)

const proof = "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"

func TestMilestoneQuorumDeadlockAndCancel(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	coordinator := chain.PackageAddress("coordinator")
	r1, r2, r3 := chain.PackageAddress("r1"), chain.PackageAddress("r2"), chain.PackageAddress("r3")
	recipient := chain.PackageAddress("recipient")
	const lane = "capital-repairs"
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	programID := treasury.CreateProgram(cross(cur), "Village upkeep", "", 0, 100, 200, 60, 0)
	treasury.AddPolicy(cross(cur), programID, lane, realmPath, 500, 500, false)

	testing.SetOriginCaller(coordinator)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, coordinator, reviewerList(r1, r2, r3), 2) }),
		"only the program sponsor can configure maintenance")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, coordinator, reviewerList(r1, r1, r3), 2) }), "reviewers must be distinct")
	Configure(cross(cur), programID, lane, coordinator, reviewerList(r1, r2, r3), 2)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, coordinator, reviewerList(r1, r2, r3), 2) }),
		"policy registration requires an unregistered lane in a draft or active program")
	if roles := GetRoles(programID, lane); roles.Lane != lane || roles.Coordinator != coordinator || roles.Reviewers[2] != r3 {
		t.Fatalf("unexpected roles: %+v", roles)
	}
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 500}})
	treasury.Open(cross(cur), programID)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(coordinator)
	wantAbort(t, revive(func() { SubmitMilestone(cross(cur), programID, lane, recipient, 100, 40, "bad", "") }),
		"evidence must be a lowercase SHA-256 digest")
	item, available := SubmitMilestone(cross(cur), programID, lane, recipient, 100, 40, proof, "Repair steps")
	m := GetMilestone(programID, lane, item)
	if item != 1 || available != 400 || m.Evidence != budget.EvidenceCommitment(programID, lane, 1, proof) ||
		m.Reservation.Memo != "Repair steps" || m.Reservation.Deadline != 140 {
		t.Fatalf("unexpected milestone: %+v", m)
	}
	path := number(programID) + "/" + lane
	renderHas(t, Render(path), "Coordinator", "Reviewer 3", "$help&func=SubmitMilestone")
	renderHas(t, Render(path+"/1"), "Repair steps", "Current address", "$help&func=Vote", "$help&func=CancelMilestone")

	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Vote(cross(cur), programID, lane, item, proof, true) }), "milestone evidence does not match")
	if Vote(cross(cur), programID, lane, item, m.Evidence, true) != treasury.Reserved {
		t.Fatal("one approval must leave the hold pending")
	}
	wantAbort(t, revive(func() { Vote(cross(cur), programID, lane, item, m.Evidence, true) }), "reviewer already voted")
	testing.SetOriginCaller(coordinator)
	wantAbort(t, revive(func() { CancelMilestone(cross(cur), programID, lane, item) }), "milestone can only be canceled before a vote")
	testing.SetOriginCaller(r2)
	if Vote(cross(cur), programID, lane, item, m.Evidence, true) != treasury.Approved {
		t.Fatal("two approvals must create a claim")
	}
	if claim := treasury.GetClaim(programID, lane, item); !claim.Exists || claim.Amount != 100 {
		t.Fatal("milestone approval did not create the recipient's claim")
	}

	testing.SetOriginCaller(coordinator)
	deadlock, _ := SubmitMilestone(cross(cur), programID, lane, r3, 120, 40, proof, "Reviewer's milestone")
	m = GetMilestone(programID, lane, deadlock)
	testing.SetOriginCaller(r3)
	wantAbort(t, revive(func() { Vote(cross(cur), programID, lane, deadlock, m.Evidence, true) }), "recipient cannot review their own milestone")
	renderHas(t, Render(path+"/2"), "Recipient · ineligible")
	testing.SetOriginCaller(r1)
	if Vote(cross(cur), programID, lane, deadlock, m.Evidence, true) != treasury.Reserved {
		t.Fatal("the second eligible reviewer can still approve")
	}
	testing.SetOriginCaller(r2)
	if Vote(cross(cur), programID, lane, deadlock, m.Evidence, false) != treasury.Rejected {
		t.Fatal("a split among the last eligible reviewers must release the hold")
	}
	m = GetMilestone(programID, lane, deadlock)
	if strings.Join(m.Votes, ",") != "approved,rejected," || m.Reservation.Status != treasury.Rejected ||
		treasury.GetLanePeriodUsage(programID, lane, 0) != 100 {
		t.Fatalf("deadlock must preserve votes and release the original usage: %+v", m)
	}

	testing.SetOriginCaller(coordinator)
	denied, _ := SubmitMilestone(cross(cur), programID, lane, recipient, 150, 40, proof, "Reject this")
	m = GetMilestone(programID, lane, denied)
	testing.SetOriginCaller(r1)
	Vote(cross(cur), programID, lane, denied, m.Evidence, false)
	testing.SetOriginCaller(r2)
	if Vote(cross(cur), programID, lane, denied, m.Evidence, false) != treasury.Rejected {
		t.Fatal("two rejections must release the hold")
	}
	testing.SetOriginCaller(coordinator)
	canceled, _ := SubmitMilestone(cross(cur), programID, lane, recipient, 120, 40, proof, "Canceled work")
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { CancelMilestone(cross(cur), programID, lane, canceled) }), "only the maintenance coordinator can cancel")
	testing.SetOriginCaller(coordinator)
	CancelMilestone(cross(cur), programID, lane, canceled)
	if treasury.GetReservation(programID, lane, canceled).Status != treasury.Canceled ||
		treasury.GetProgram(programID).Balance.Available != 400 {
		t.Fatal("cancel must release the unvoted hold")
	}
}

func TestRotateReviewerKeepsSignedVotes(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	coordinator := chain.PackageAddress("coordinator")
	r1, r2, r3 := chain.PackageAddress("r1"), chain.PackageAddress("r2"), chain.PackageAddress("r3")
	replacement := chain.PackageAddress("replacement")
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	programID := treasury.CreateProgram(cross(cur), "", "", 0, 100, 200, 60, 0)
	const lane = "repairs"
	treasury.AddPolicy(cross(cur), programID, lane, realmPath, 500, 500, false)
	Configure(cross(cur), programID, lane, coordinator, reviewerList(r1, r2, r3), 2)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 500}})
	treasury.Open(cross(cur), programID)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(coordinator)
	item, _ := SubmitMilestone(cross(cur), programID, lane, replacement, 100, 40, proof, "")
	digest := GetMilestone(programID, lane, item).Evidence
	testing.SetOriginCaller(r1)
	Vote(cross(cur), programID, lane, item, digest, true)
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), programID, lane, 0, replacement) }), "only the program sponsor can rotate reviewers")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), programID, lane, 3, replacement) }), "reviewer index is out of range")
	wantAbort(t, revive(func() { RotateReviewer(cross(cur), programID, lane, 0, r2) }), "reviewers must be distinct")
	RotateReviewer(cross(cur), programID, lane, 0, replacement)
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Vote(cross(cur), programID, lane, item, digest, true) }), "only a registered maintenance reviewer can vote")
	testing.SetOriginCaller(sponsor)
	RotateReviewer(cross(cur), programID, lane, 2, r1)
	testing.SetOriginCaller(r1)
	wantAbort(t, revive(func() { Vote(cross(cur), programID, lane, item, digest, true) }), "reviewer already voted")
	testing.SetOriginCaller(r2)
	if Vote(cross(cur), programID, lane, item, digest, true) != treasury.Approved {
		t.Fatal("a rotation must retain the replaced signer's prior vote")
	}
	if voters := GetMilestone(programID, lane, item).Voters; len(voters) != 3 || voters[0] != r1 || voters[1] != r2 || voters[2] != "" {
		t.Fatal("vote attribution must survive rotation")
	}
	renderHas(t, Render(number(programID)+"/"+lane+"/1"), string(replacement), string(r1), "Already voted")
}

func TestIndependentLanesAndRotationDeadlock(cur realm, t *testing.T) {
	sponsor, coordinator := chain.PackageAddress("sponsor"), chain.PackageAddress("coordinator")
	r1, r2, r3, r4 := chain.PackageAddress("r1"), chain.PackageAddress("r2"), chain.PackageAddress("r3"), chain.PackageAddress("r4")
	recipient := chain.PackageAddress("recipient")
	const lane = "roads"
	const other = "parks"
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Two infrastructure lanes", "", 0, 50, 100, 20, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 500, 500, false)
	treasury.AddPolicy(cross(cur), id, other, realmPath, 500, 500, false)
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, coordinator, reviewerList(r1, r2), 3) }),
		"maintenance requires 2 to 7 reviewers and a quorum of 2 to the reviewer count")
	Configure(cross(cur), id, lane, coordinator, reviewerList(r1, r2, r3, r4), 3)
	Configure(cross(cur), id, other, coordinator, reviewerList(r1, r2), 2)
	roles := GetRoles(id, lane)
	roles.Reviewers[0] = recipient
	if GetRoles(id, lane).Reviewers[0] != r1 {
		t.Fatal("role query exposed the stored reviewer list")
	}
	wantAbort(t, revive(func() { RotateCoordinator(cross(cur), id, other, r1) }), "coordinator cannot be a reviewer")
	RotateCoordinator(cross(cur), id, other, r3)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 500}})
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(coordinator)
	first, _ := SubmitMilestone(cross(cur), id, lane, recipient, 100, 20, proof, "")
	testing.SetOriginCaller(r3)
	wantAbort(t, revive(func() { SubmitMilestone(cross(cur), id, other, r2, 100, 20, proof, "") }),
		"milestone recipient leaves too few eligible reviewers for quorum")
	second, _ := SubmitMilestone(cross(cur), id, other, recipient, 100, 20, proof, "")
	evidence := GetMilestone(id, lane, first).Evidence
	if first != 1 || second != 1 || evidence == GetMilestone(id, other, second).Evidence {
		t.Fatal("the lane must isolate IDs and bind commitments")
	}
	testing.SetOriginCaller(r1)
	Vote(cross(cur), id, lane, first, evidence, true)
	testing.SetOriginCaller(r2)
	if Vote(cross(cur), id, lane, first, evidence, false) != treasury.Reserved {
		t.Fatal("both outcomes were still possible before rotation")
	}
	testing.SetOriginCaller(sponsor)
	RotateReviewer(cross(cur), id, lane, 2, recipient)
	testing.SetOriginCaller(chain.PackageAddress("observer"))
	ResolveDeadlock(cross(cur), id, lane, first)
	if GetMilestone(id, lane, first).Reservation.Status != treasury.Rejected ||
		GetMilestone(id, other, second).Reservation.Status != treasury.Reserved ||
		treasury.GetLanePeriodUsage(id, lane, 0) != 0 {
		t.Fatal("deadlock must release only the affected lane")
	}
}

func reviewerList(reviewers ...address) string {
	var parts []string
	for _, reviewer := range reviewers {
		parts = append(parts, string(reviewer))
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
