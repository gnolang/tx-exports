package optimistic

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const proof = "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"

func TestChallengeVetoSettlementAndRotation(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	proposer, g1, g2 := chain.PackageAddress("proposer"), chain.PackageAddress("guardian1"), chain.PackageAddress("guardian2")
	recipient, observer := chain.PackageAddress("recipient"), chain.PackageAddress("observer")
	const lane = "emergency"
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	programID := treasury.CreateProgram(cross(cur), "Emergency response", "", 150000, 100, 200, 25, 0)
	treasury.AddPolicy(cross(cur), programID, lane, realmPath, 200000, 150000, true)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, proposer, g1, g2, 6) }),
		"only the program sponsor can configure optimistic policy")
	testing.SetOriginCaller(sponsor)
	for _, challenge := range []int64{0, 1, 24, 25} {
		wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, proposer, g1, g2, challenge) }),
			"challenge window requires at least 2 blocks and a 2-block settlement buffer")
	}
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, proposer, g1, g1, 6) }), "guardians must be distinct")
	Configure(cross(cur), programID, lane, proposer, g1, g2, 6)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	treasury.Open(cross(cur), programID)
	testing.SetOriginSend(nil)
	path := number(programID) + "/" + lane
	renderHas(t, Render(path), "Challenge window", "Guardian 2", "$help&func=RotateGuardian", "$help&func=Propose")
	testing.SetOriginCaller(proposer)
	wantAbort(t, revive(func() { Propose(cross(cur), programID, lane, proposer, 1000, 10, proof, "") }), "proposer cannot be the recipient")
	wantAbort(t, revive(func() { Propose(cross(cur), programID, lane, recipient, 100000, 6, proof, "") }),
		"hold must leave at least 2 blocks after the challenge window")
	wantAbort(t, revive(func() { Propose(cross(cur), programID, lane, recipient, 100000, 10, "bad-proof", "") }),
		"evidence must be a lowercase SHA-256 digest")
	item, available := Propose(cross(cur), programID, lane, g1, 100000, 10, proof, "Restore water")
	view := GetProposal(programID, lane, item)
	if item != 1 || available != 100000 || view.ChallengeEnd != 106 || view.Reservation.Deadline != 110 ||
		view.Evidence != budget.EvidenceCommitment(programID, lane, item, proof) {
		t.Fatalf("unexpected proposal: %+v", view)
	}
	renderHas(t, Render(path+"/1"), "Challenge ends at block", "Restore water", "$help&func=Veto")
	testing.SetHeight(105)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Veto(cross(cur), programID, lane, item, "") }), "only an optimistic guardian can veto")
	testing.SetOriginCaller(g1)
	wantAbort(t, revive(func() { Veto(cross(cur), programID, lane, item, "invalid | reason") }),
		"memo contains a control or unsupported Markdown character")
	Veto(cross(cur), programID, lane, item, "Alternate route available")
	view = GetProposal(programID, lane, item)
	if view.VetoedBy != g1 || view.VetoReason != "Alternate route available" || view.Reservation.Status != treasury.Rejected ||
		treasury.GetLanePeriodUsage(programID, lane, 0) != 0 || treasury.GetProgram(programID).Balance.Available != 200000 {
		t.Fatalf("a veto must release the hold and preserve the reason: %+v", view)
	}
	renderHas(t, Render(path+"/1"), "Alternate route available", "Vetoed by")
	wantAbort(t, revive(func() { Settle(cross(cur), programID, lane, item) }), "proposal was vetoed")

	testing.SetOriginCaller(proposer)
	pending, _ := Propose(cross(cur), programID, lane, recipient, 100000, 10, proof, "Generator hire")
	testing.SetOriginCaller(observer)
	testing.SetHeight(110)
	wantAbort(t, revive(func() { Settle(cross(cur), programID, lane, pending) }), "challenge window is still open")
	testing.SetHeight(111)
	testing.SetOriginCaller(g2)
	wantAbort(t, revive(func() { Veto(cross(cur), programID, lane, pending, "Too late") }), "challenge window has ended")
	renderHas(t, Render(path+"/2"), "Anyone can", "$help&func=Settle")
	testing.SetOriginCaller(observer)
	Settle(cross(cur), programID, lane, pending)
	if view := GetProposal(programID, lane, pending); !view.Settled || view.Reservation.Status != treasury.Approved {
		t.Fatalf("a permissionless settlement must approve the hold: %+v", view)
	}
	wantAbort(t, revive(func() { Settle(cross(cur), programID, lane, pending) }), "proposal already settled")

	wantAbort(t, revive(func() { RotateGuardian(cross(cur), programID, lane, 1, observer) }), "only the program sponsor can rotate guardians")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { RotateGuardian(cross(cur), programID, lane, 2, observer) }), "guardian index must be 0 or 1")
	wantAbort(t, revive(func() { RotateGuardian(cross(cur), programID, lane, 1, proposer) }), "proposer cannot be a guardian")
	RotateGuardian(cross(cur), programID, lane, 1, observer)
	if config := GetConfig(programID, lane); config.Guardians != [2]address{g1, observer} || config.ChallengeBlocks != 6 || config.Lane != lane {
		t.Fatalf("unexpected rotated config: %+v", config)
	}
	testing.SetOriginCaller(proposer)
	canceled, _ := Propose(cross(cur), programID, lane, recipient, 20000, 10, proof, "Extra rental")
	testing.SetOriginCaller(g2)
	wantAbort(t, revive(func() { Veto(cross(cur), programID, lane, canceled, "") }), "only an optimistic guardian can veto")
	wantAbort(t, revive(func() { CancelProposal(cross(cur), programID, lane, canceled) }), "only the optimistic proposer can cancel")
	testing.SetOriginCaller(proposer)
	CancelProposal(cross(cur), programID, lane, canceled)
	if GetProposal(programID, lane, canceled).Reservation.Status != treasury.Canceled {
		t.Fatal("the proposer must be able to cancel a pending hold")
	}
	expiring, _ := Propose(cross(cur), programID, lane, recipient, 20000, 8, proof, "Short hold")
	testing.SetHeight(119)
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Settle(cross(cur), programID, lane, expiring) }), "reservation deadline reached")
	if GetProposal(programID, lane, expiring).Settled {
		t.Fatal("a deadline abort must not mark the proposal settled")
	}
}

func TestTwoOptimisticLanesAndMinimumSettlementWindow(cur realm, t *testing.T) {
	sponsor, proposer := chain.PackageAddress("sponsor"), chain.PackageAddress("proposer")
	g1, g2 := chain.PackageAddress("guardian1"), chain.PackageAddress("guardian2")
	recip, replacement := chain.PackageAddress("recipient"), chain.PackageAddress("replacement")
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Emergencies", "", 0, 20, 40, 10, 0)
	for _, lane := range []string{"response", "backup"} {
		treasury.AddPolicy(cross(cur), id, lane, realmPath, 100, 100, true)
		Configure(cross(cur), id, lane, proposer, g1, g2, 2)
	}
	wantAbort(t, revive(func() { RotateProposer(cross(cur), id, "backup", g1) }), "proposer cannot be a guardian")
	RotateProposer(cross(cur), id, "backup", replacement)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200}})
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(proposer)
	wantAbort(t, revive(func() { Propose(cross(cur), id, "backup", recip, 20, 4, proof, "") }), "only the optimistic proposer can submit")
	wantAbort(t, revive(func() { Propose(cross(cur), id, "response", recip, 20, 3, proof, "") }), "hold must leave at least 2 blocks after the challenge window")
	a, _ := Propose(cross(cur), id, "response", recip, 20, 4, proof, "")
	testing.SetOriginCaller(replacement)
	b, _ := Propose(cross(cur), id, "backup", recip, 30, 4, proof, "")
	testing.SetHeight(103)
	Settle(cross(cur), id, "response", a)
	if a != 1 || b != 1 || !GetProposal(id, "response", a).Settled || GetProposal(id, "backup", b).Settled {
		t.Fatal("the minimum hold must allow settlement after the first eligible block")
	}
	testing.SetHeight(104)
	wantAbort(t, revive(func() { Settle(cross(cur), id, "backup", b) }), "reservation deadline reached")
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
