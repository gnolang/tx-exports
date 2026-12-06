package tavernescrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

func resetStateForTest() {
	nextQuestID = 1
	questList = nil
	questByID = make(map[int64]*Quest)
}

func mustPanic(t *testing.T, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected abort, but call succeeded")
	}
}

func TestCreateSplitSubmitAndApproveWithDustConservation(cur realm, t *testing.T) {
	resetStateForTest()

	pkgAddr := chain.PackageAddress("gno.land/r/g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h/tavernescrow")
	sponsor := address("g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h")
	devA := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	devB := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	devC := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")

	// Odd amount (1000001 ugnot) across 3 contributors (5000 / 3333 / 1667 bps) tests dust remainder handling.
	vaultCoins := chain.Coins{{Denom: "ugnot", Amount: 1000001}}
	testing.IssueCoins(pkgAddr, vaultCoins)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(vaultCoins)

	qid := CreateQuest(cross(cur), "Ship Onyx RPC Indexer", "https://github.com/briantrivo/tavernescrow-realm", 3600)
	if qid != 1 {
		t.Fatalf("expected quest id 1, got %d", qid)
	}

	// Reject split sum != 10000 bps.
	mustPanic(t, func() {
		SetSplit(cross(cur), qid, devA.String()+","+devB.String(), "5000,4000")
	})

	// Configure valid 10000 bps split across 3 contributors.
	SetSplit(cross(cur), qid, devA.String()+","+devB.String()+","+devC.String(), "5000,3333,1667")

	// Contributor A submits deliverable proof.
	testing.SetRealm(testing.NewUserRealm(devA))
	SubmitWork(cross(cur), qid, "https://github.com/briantrivo/tavernescrow-realm/commit/abc123", "sha256:9f86d081")

	// Non-sponsor cannot approve & settle.
	mustPanic(t, func() {
		ApproveAndSplit(cross(cur), qid)
	})

	// Sponsor settles and distributes exact integer ugnot without rounding loss.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	summary := ApproveAndSplit(cross(cur), qid)
	if !strings.Contains(summary, devA.String()) {
		t.Fatalf("unexpected payout summary: %s", summary)
	}

	b := banker.NewReadonlyBanker()
	paidA := b.GetCoin(devA, "ugnot")
	paidB := b.GetCoin(devB, "ugnot")
	paidC := b.GetCoin(devC, "ugnot")
	if paidA+paidB+paidC != 1000001 {
		t.Fatalf("dust leak! sum paid = %d, expected 1000001", paidA+paidB+paidC)
	}
	if paidA != 500001 || paidB != 333300 || paidC != 166700 {
		t.Fatalf("unexpected split math: A=%d B=%d C=%d", paidA, paidB, paidC)
	}

	home := Render("")
	if !strings.Contains(home, "Ship Onyx RPC Indexer") || !strings.Contains(home, "SETTLED") {
		t.Fatalf("home Render missing expected settled quest: %s", home)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "sha256:9f86d081") {
		t.Fatalf("detail Render missing proof hash: %s", detail)
	}
}

func TestCancelExpiredRefundsSponsor(cur realm, t *testing.T) {
	resetStateForTest()

	pkgAddr := chain.PackageAddress("gno.land/r/g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h/tavernescrow")
	sponsor := address("g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 500000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})

	qid := CreateQuest(cross(cur), "Timeout Safety Quest", "https://example.org/spec", 10)
	// Cannot cancel before deadline.
	mustPanic(t, func() {
		CancelExpired(cross(cur), qid)
	})

	// Force past deadline on quest record to test deterministic refund path.
	questByID[qid].Deadline = time.Now().Add(-1 * time.Second)
	refunded := CancelExpired(cross(cur), qid)
	if refunded != 500000 {
		t.Fatalf("expected 500000 refund, got %d", refunded)
	}
	if questByID[qid].Status != StatusCancelled {
		t.Fatalf("expected CANCELLED status, got %s", questByID[qid].Status)
	}
}

func TestValidationGuardsAndRenderPaths(cur realm, t *testing.T) {
	resetStateForTest()
	emptyHome := Render("")
	if !strings.Contains(emptyHome, "No quests created yet") {
		t.Fatalf("expected empty notice, got: %s", emptyHome)
	}

	pkgAddr := chain.PackageAddress("gno.land/r/g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h/tavernescrow")
	sponsor := address("g18t5j7uynh792w07stjy06xaq6xh4cc0s0s9j2h")
	devA := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 200000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))

	// Zero-ugnot quest must panic.
	testing.SetOriginSend(nil)
	mustPanic(t, func() {
		CreateQuest(cross(cur), "Unfunded", "https://example.org", 60)
	})

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200000}})
	qid := CreateQuest(cross(cur), "Split Guard Check", "https://example.org/spec", 60)

	// Duplicate contributor address must panic.
	mustPanic(t, func() {
		SetSplit(cross(cur), qid, devA.String()+","+devA.String(), "5000,5000")
	})

	if !strings.Contains(Render("quest/999"), "Not Found") {
		t.Fatalf("expected Not Found render for unknown quest")
	}
}
