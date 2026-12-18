package tavernescrow

import (
	"chain"
	"testing"

	"gno.land/p/g1jsam9sv0pf5lmv87p2ysaluj3g8f6fpca804lh/tavernkit"
)

var (
	patronA  = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	builderB = address("g1jg8mtutu9khhfw87aetvq2eu7h7r22y3xyhu4q")
)

func TestCreateAndRender(cur realm, t *testing.T) {
	testing.SetOriginCaller(patronA)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	id := CreateQuest(cross(cur), "Write gno tests", "ship it", address(""), 0)
	q := getQuest(id)
	if q.Status != tavernkit.StatusOpen {
		t.Fatalf("status %s", q.Status)
	}
	if q.Bounty != 2_000_000 {
		t.Fatalf("bounty %d", q.Bounty)
	}
	if q.Patron != patronA {
		t.Fatalf("patron mismatch %s", q.Patron)
	}
	md := Render("")
	if len(md) < 20 {
		t.Fatal("render too short")
	}
	if QuestCount() < 1 {
		t.Fatal("expected quest count")
	}
}

func TestClaimSubmitApprove(cur realm, t *testing.T) {
	testing.SetOriginCaller(patronA)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 3_000_000)})
	id := CreateQuest(cross(cur), "Build realm UI", "ship it", address(""), 0)

	testing.SetOriginCaller(builderB)
	ClaimQuest(cross(cur), id)
	if getQuest(id).Status != tavernkit.StatusClaimed {
		t.Fatalf("expected claimed, got %s", getQuest(id).Status)
	}
	SubmitProof(cross(cur), id, "https://github.com/AdminNull0/tavernescrow")
	if getQuest(id).Status != tavernkit.StatusSubmitted {
		t.Fatal("expected submitted")
	}

	testing.SetOriginCaller(patronA)
	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", 3_000_000)})
	ApprovePayout(cross(cur), id)
	if getQuest(id).Status != tavernkit.StatusPaid {
		t.Fatalf("expected paid, got %s", getQuest(id).Status)
	}
	if ReputationOf(builderB) < 10 {
		t.Fatalf("expected reputation >= 10, got %d", ReputationOf(builderB))
	}
	rep := Render("reputation")
	if len(rep) < 10 {
		t.Fatal("reputation render empty")
	}
}
