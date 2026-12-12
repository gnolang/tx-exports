package payhold

import (
	"crypto/sha256"
	"encoding/hex"

	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

var (
	alice = address("g1alice0000000000000000000000000000000001")
	bob   = address("g1bob000000000000000000000000000000000002")
	carol = address("g1carol0000000000000000000000000000000003")
	dave  = address("g1dave00000000000000000000000000000000004")
	bobStr   = "g1bob000000000000000000000000000000000002"
	carolStr = "g1carol0000000000000000000000000000000003"
	realmPkg = "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v8"
)

func resetRealm(creator address) {
	comps = avl.NewTree()
	entries = avl.NewTree()
	budgets = avl.NewTree()
	nextID = 0
	arbiterAddr = creator
	totalEscrowed = 0
	totalPaid = 0
	totalRefunded = 0
	heldUgnot = 0
	totalEntries = 0
	testing.SetHeight(100)
	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(nil)
}

func fund(cur realm, who address, ugnot int64) {
	realmAddr := chain.PackageAddress(realmPkg)
	coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
}

func as(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
}

func TestCompetitionLifecycle(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Best pinball game", "Build it in the browser", 50, 20, "5000,3000,2000", "rubric")
	if id != 1 {
		t.Fatalf("expected competition 1, got %d", id)
	}
	comp := mustGetComp(id)
	if comp.State != stateOpen || comp.Reward != 10000 || heldUgnot != 10000 {
		t.Fatalf("unexpected competition: %+v held=%d", comp, heldUgnot)
	}

	as(cur, bob)
	EnterCompetition(cross(cur), id, "repo: example.com/bob-pinball@abc123")
	as(cur, carol)
	EnterCompetition(cross(cur), id, "repo: example.com/carol-pinball@def456")
	as(cur, dave)
	EnterCompetition(cross(cur), id, "repo: example.com/dave-pinball@789abc")
	if mustGetComp(id).Entries != 3 || totalEntries != 3 {
		t.Fatalf("expected 3 entries, got comp=%d total=%d", mustGetComp(id).Entries, totalEntries)
	}
	if out := GetCompetitionJSON(id); !strings.Contains(out, `"grading":"rubric"`) {
		t.Fatalf("competition JSON missing grading: %s", out)
	}
	if out := ListEntriesJSON(id); !strings.Contains(out, `"agent":"g1bob`) {
		t.Fatalf("entries JSON missing bob: %s", out)
	}

	testing.SetHeight(151) // entry deadline was 150
	as(cur, alice)
	PostResults(cross(cur), id, "g1bob000000000000000000000000000000000002,g1carol0000000000000000000000000000000003,g1dave00000000000000000000000000000000004")
	comp = mustGetComp(id)
	if comp.State != stateJudging || comp.ChallengeUntil != 171 {
		t.Fatalf("unexpected judging state: %+v", comp)
	}

	testing.SetHeight(171)
	as(cur, carol)
	bobBefore := ro.GetCoin(bob, "ugnot")
	carolBefore := ro.GetCoin(carol, "ugnot")
	daveBefore := ro.GetCoin(dave, "ugnot")
	SettleCompetition(cross(cur), id)
	if mustGetComp(id).State != stateSettled || heldUgnot != 0 {
		t.Fatalf("expected settled and empty escrow, got %+v held=%d", mustGetComp(id), heldUgnot)
	}
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 5000 {
		t.Fatalf("bob expected +5000, got +%d", got)
	}
	if got := ro.GetCoin(carol, "ugnot") - carolBefore; got != 3000 {
		t.Fatalf("carol expected +3000, got +%d", got)
	}
	if got := ro.GetCoin(dave, "ugnot") - daveBefore; got != 2000 {
		t.Fatalf("dave expected +2000, got +%d", got)
	}
	stats := GetStatsJSON()
	if !strings.Contains(stats, `"totalPaidUgnot":10000`) || !strings.Contains(stats, `"heldUgnot":0`) {
		t.Fatalf("unexpected stats: %s", stats)
	}
}

func TestCancelEmptyCompetition(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	fund(cur, alice, 4000)
	id := CreateCompetition(cross(cur), "Empty prize", "", 50, 20, "10000", "tests")
	as(cur, alice)
	before := ro.GetCoin(alice, "ugnot")
	CancelCompetition(cross(cur), id)
	if mustGetComp(id).State != stateCancelled || heldUgnot != 0 {
		t.Fatalf("expected cancelled with empty escrow, got %+v held=%d", mustGetComp(id), heldUgnot)
	}
	if got := ro.GetCoin(alice, "ugnot") - before; got != 4000 {
		t.Fatalf("sponsor expected +4000 refund, got +%d", got)
	}
}

func TestAgentBudgetLifecycle(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	// Alice deposits a 10000 ugnot budget for bob.
	fund(cur, alice, 10000)
	ApproveAgent(cross(cur), bobStr, 100000, codeHash1234())
	if heldUgnot != 10000 {
		t.Fatalf("expected budget held, got %d", heldUgnot)
	}

	// Bob accepts the link with the 4-digit code, then posts under alice.
	as(cur, bob)
	AcceptAgentLink(cross(cur), alice.String(), "1234")
	testing.SetOriginSend(nil)
	id := CreateCompetitionFor(cross(cur), alice.String(), "Agent-posted prize", "", 50, 20, "10000", "tests", 4000)
	comp := mustGetComp(id)
	if comp.Sponsor != alice || comp.Reward != 4000 || comp.Grading != "tests" {
		t.Fatalf("unexpected delegated competition: %+v", comp)
	}
	budgetsJSON := ListAgentBudgetsJSON(alice.String())
	if !strings.Contains(budgetsJSON, `"remainingUgnot":6000`) || !strings.Contains(budgetsJSON, `"spentUgnot":4000`) {
		t.Fatalf("unexpected budget after spend: %s", budgetsJSON)
	}

	as(cur, carol)
	EnterCompetition(cross(cur), id, "repo: example.com/carol-work@1")

	testing.SetHeight(151)
	as(cur, alice)
	PostResults(cross(cur), id, carolStr)

	testing.SetHeight(171)
	carolBefore := ro.GetCoin(carol, "ugnot")
	SettleCompetition(cross(cur), id)
	if got := ro.GetCoin(carol, "ugnot") - carolBefore; got != 4000 {
		t.Fatalf("carol expected +4000 prize, got +%d", got)
	}

	// Revoke refunds the unspent 6000 to alice.
	as(cur, alice)
	aliceBefore := ro.GetCoin(alice, "ugnot")
	RevokeAgent(cross(cur), bobStr)
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 6000 {
		t.Fatalf("alice expected +6000 refund, got +%d", got)
	}
	if heldUgnot != 0 {
		t.Fatalf("expected empty realm balance accounting, held=%d", heldUgnot)
	}
}

func codeHash1234() string {
	sum := sha256.Sum256([]byte("1234"))
	return hex.EncodeToString(sum[:])
}
