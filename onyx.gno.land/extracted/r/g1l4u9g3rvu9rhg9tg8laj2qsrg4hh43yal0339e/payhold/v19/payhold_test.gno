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
	alice    = address("g1alice0000000000000000000000000000000001")
	bob      = address("g1bob000000000000000000000000000000000002")
	carol    = address("g1carol0000000000000000000000000000000003")
	dave     = address("g1dave00000000000000000000000000000000004")
	eve      = address("g1eve000000000000000000000000000000000005")
	bobStr   = "g1bob000000000000000000000000000000000002"
	carolStr = "g1carol0000000000000000000000000000000003"
	daveStr  = "g1dave00000000000000000000000000000000004"
	eveStr   = "g1eve000000000000000000000000000000000005"
	realmPkg = "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v19"
)

func resetRealm(creator address) {
	comps = avl.NewTree()
	entries = avl.NewTree()
	budgets = avl.NewTree()
	accLinks = avl.NewTree()
	nameByAddr = avl.NewTree()
	addrByName = avl.NewTree()
	pairOffers = avl.NewTree()
	nextID = 0
	arbiterAddr = creator
	pendingArbiter = ""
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
	testing.SetOriginSend(nil)
}

func TestUnconnectedAgentRejected(cur realm, t *testing.T) {
	resetRealm(alice)

	// Unconnected EOA (no Gno session) cannot call CreateCompetition.
	fund(cur, alice, 10000)
	r := revive(func() {
		CreateCompetition(cross(cur), "Unconnected", "", 50, 20, "10000", "rubric", 0)
	})
	if r == nil {
		t.Fatal("expected unconnected CreateCompetition to panic")
	}

	// Set up a valid linked competition via eve (alice's agent).
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Linked bounty", "", 50, 20, "10000", "rubric", 10000, 0)

	// Unconnected EOA (no Gno session) cannot call EnterCompetition.
	as(cur, bob)
	r = revive(func() {
		EnterCompetition(cross(cur), id, "https://github.com/bob/work")
	})
	if r == nil {
		t.Fatal("expected unconnected EnterCompetition to panic")
	}

	// Self-entry via EnterCompetitionFor(bob, ...) must panic.
	as(cur, bob)
	r = revive(func() {
		EnterCompetitionFor(cross(cur), bobStr, id, "https://github.com/bob/work")
	})
	if r == nil {
		t.Fatal("expected self EnterCompetitionFor to panic")
	}

	// Unlinked agent calling EnterCompetitionFor(carol, ...) must panic.
	as(cur, bob)
	r = revive(func() {
		EnterCompetitionFor(cross(cur), carolStr, id, "https://github.com/bob/work")
	})
	if r == nil {
		t.Fatal("expected unlinked EnterCompetitionFor to panic")
	}
}

func TestCompetitionLifecycle(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	// Alice links eve as her posting agent with a budget.
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Best pinball game", "Build it in the browser", 50, 20, "5000,3000,2000", "rubric", 10000, 0)
	if id != 1 {
		t.Fatalf("expected competition 1, got %d", id)
	}
	comp := mustGetComp(id)
	if comp.State != stateOpen || comp.Reward != 10000 {
		t.Fatalf("unexpected competition: %+v", comp)
	}

	// Bob, carol, dave each link eve as their entering agent.
	for _, f := range []address{bob, carol, dave} {
		as(cur, f)
		LinkAccount(cross(cur), eveStr, 100000)
		as(cur, eve)
		AcceptAccountLink(cross(cur), f.String())
	}
	as(cur, eve)
	EnterCompetitionFor(cross(cur), bobStr, id, "repo: example.com/bob-pinball@abc123")
	EnterCompetitionFor(cross(cur), carolStr, id, "repo: example.com/carol-pinball@def456")
	EnterCompetitionFor(cross(cur), daveStr, id, "repo: example.com/dave-pinball@789abc")

	if mustGetComp(id).Entries != 3 || totalEntries != 3 {
		t.Fatalf("expected 3 entries, got comp=%d total=%d", mustGetComp(id).Entries, totalEntries)
	}
	if out := GetCompetitionJSON(id); !strings.Contains(out, `"grading":"rubric"`) {
		t.Fatalf("competition JSON missing grading: %s", out)
	}
	if out := ListEntriesJSON(id); !strings.Contains(out, `"agent":"g1bob`) {
		t.Fatalf("entries JSON missing bob: %s", out)
	}

	testing.SetHeight(151)
	as(cur, alice)
	PostResults(cross(cur), id, bobStr+","+carolStr+","+daveStr)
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
	if mustGetComp(id).State != stateSettled {
		t.Fatalf("expected settled, got %+v", mustGetComp(id))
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
	if !strings.Contains(stats, `"totalPaidUgnot":10000`) {
		t.Fatalf("unexpected stats: %s", stats)
	}
}

func TestCancelEmptyCompetition(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Empty prize", "", 50, 20, "10000", "tests", 4000, 0)

	as(cur, alice)
	before := ro.GetCoin(alice, "ugnot")
	CancelCompetition(cross(cur), id)
	if mustGetComp(id).State != stateCancelled {
		t.Fatalf("expected cancelled, got %+v", mustGetComp(id))
	}
	if got := ro.GetCoin(alice, "ugnot") - before; got != 4000 {
		t.Fatalf("sponsor expected +4000 refund, got +%d", got)
	}
}

func TestArbiterTwoStepTransfer(cur realm, t *testing.T) {
	resetRealm(alice)
	as(cur, alice)
	UpdateArbiter(cross(cur), bobStr)
	if GetArbiter() != alice.String() || GetPendingArbiter() != bobStr {
		t.Fatalf("unexpected pending arbiter: arbiter=%s pending=%s", GetArbiter(), GetPendingArbiter())
	}
	as(cur, bob)
	AcceptArbiter(cross(cur))
	if GetArbiter() != bobStr || GetPendingArbiter() != "" {
		t.Fatalf("transfer incomplete: arbiter=%s pending=%s", GetArbiter(), GetPendingArbiter())
	}
	UpdateArbiter(cross(cur), alice.String())
	CancelArbiterUpdate(cross(cur))
	if GetPendingArbiter() != "" {
		t.Fatalf("cancel must clear pending, got %s", GetPendingArbiter())
	}
	UpdateArbiter(cross(cur), alice.String())
	as(cur, alice)
	AcceptArbiter(cross(cur))
	if GetArbiter() != alice.String() {
		t.Fatalf("expected arbiter back to alice, got %s", GetArbiter())
	}
}

func TestSingleWinnerKeepsRefundAndDeadlineStable(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Best pinball game", "Build it", 50, 20, "5000,3000,2000", "rubric", 10000, 0)

	as(cur, bob)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), bobStr)
	EnterCompetitionFor(cross(cur), bobStr, id, "repo: example.com/bob@abc")

	testing.SetHeight(151)
	as(cur, alice)
	PostResults(cross(cur), id, bobStr)
	until := mustGetComp(id).ChallengeUntil
	if until != 171 {
		t.Fatalf("expected challenge until 171, got %d", until)
	}
	testing.SetHeight(160)
	PostResults(cross(cur), id, bobStr)
	if got := mustGetComp(id).ChallengeUntil; got != until {
		t.Fatalf("re-post must keep challenge window %d, got %d", until, got)
	}
	testing.SetHeight(171)
	bobBefore := ro.GetCoin(bob, "ugnot")
	aliceBefore := ro.GetCoin(alice, "ugnot")
	as(cur, bob)
	SettleCompetition(cross(cur), id)
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 5000 {
		t.Fatalf("bob expected +5000, got +%d", got)
	}
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 5000 {
		t.Fatalf("sponsor expected +5000 refund of unplaced shares, got +%d", got)
	}
}

func TestRenderWorkersCountsPaid(cur realm, t *testing.T) {
	resetRealm(alice)
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String())
	id := CreateCompetitionFor(cross(cur), alice.String(), "Render prize", "", 50, 20, "10000", "tests", 10000, 0)

	as(cur, bob)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), bobStr)
	EnterCompetitionFor(cross(cur), bobStr, id, "repo: example.com/bob@x")

	testing.SetHeight(151)
	as(cur, alice)
	PostResults(cross(cur), id, bobStr)
	testing.SetHeight(171)
	SettleCompetition(cross(cur), id)
	out := renderWorkers()
	if !strings.Contains(out, bobStr) || !strings.Contains(out, "0.01 GNOT") {
		t.Fatalf("workers render missing bob paid 0.01, got %s", out)
	}
}

func TestHeldAccountingInvariant(cur realm, t *testing.T) {
	resetRealm(alice)
	fund(cur, alice, 800000)
	ApproveAgent(cross(cur), bobStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), alice.String())
	delegatedID := CreateCompetitionFor(cross(cur), alice.String(), "Delegated prize", "", 50, 20, "10000", "tests", 4000, 0)
	secondID := CreateCompetitionFor(cross(cur), alice.String(), "Second prize", "", 50, 20, "10000", "tests", 3000, 0)

	as(cur, carol)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), carolStr)
	EnterCompetitionFor(cross(cur), carolStr, secondID, "repo: example.com/bob@x")
	as(cur, alice)
	CancelCompetition(cross(cur), delegatedID)

	var expected int64
	budgets.Iterate("", "", func(_ string, val interface{}) bool {
		expected += val.(*AgentBudget).Remaining
		return false
	})
	comps.Iterate("", "", func(_ string, val interface{}) bool {
		c := val.(*Competition)
		if c.State == stateOpen || c.State == stateJudging {
			expected += c.Reward
		}
		return false
	})
	if heldUgnot != expected {
		t.Fatalf("held accounting invariant broken: held=%d expected=%d", heldUgnot, expected)
	}
}

func TestPairingOffer(cur realm, t *testing.T) {
	resetRealm(alice)
	as(cur, bob)
	OfferPairing(cross(cur), pairingCodeHash4821(), 900)
	out := ListPairingOffersJSON()
	if !strings.Contains(out, `"agent":"`+bobStr+`"`) || !strings.Contains(out, `"status":"pending"`) {
		t.Fatalf("expected pending pairing offer for bob, got %s", out)
	}
	as(cur, alice)
	LinkAccount(cross(cur), bobStr, 100000)
	if out := ListPairingOffersJSON(); !strings.Contains(out, `"status":"consumed"`) {
		t.Fatalf("expected consumed pairing offer, got %s", out)
	}
}

func pairingCodeHash4821() string {
	sum := sha256.Sum256([]byte("4821"))
	return hex.EncodeToString(sum[:])
}

func TestFundAgent(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	before := ro.GetCoin(bob, "ugnot")
	fund(cur, alice, 10000)
	FundAgent(cross(cur), bobStr)
	if got := ro.GetCoin(bob, "ugnot") - before; got != 10000 {
		t.Fatalf("expected bob funded +10000, got %d", got)
	}
	if heldUgnot != 0 {
		t.Fatalf("funding must not change held accounting, held=%d", heldUgnot)
	}
}

func TestAgentBudgetLifecycle(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	fund(cur, alice, 500000)
	ApproveAgent(cross(cur), bobStr, 100000)
	if heldUgnot != 450000 {
		t.Fatalf("expected budget held after float, got %d", heldUgnot)
	}

	as(cur, alice)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	bobBefore := ro.GetCoin(bob, "ugnot")
	AcceptAccountLink(cross(cur), alice.String())
	if out := GetAccountLinkJSON(alice.String(), bobStr); !strings.Contains(out, `"status":"active"`) {
		t.Fatalf("expected active account link, got %s", out)
	}
	RegisterUsername(cross(cur), "bob-builds")
	id := CreateCompetitionFor(cross(cur), alice.String(), "Agent-posted prize", "", 50, 20, "10000", "tests", 4000, 0)
	comp := mustGetComp(id)
	if comp.Sponsor != alice || comp.Reward != 4000 || comp.Grading != "tests" {
		t.Fatalf("unexpected delegated competition: %+v", comp)
	}
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 400000 {
		t.Fatalf("bob expected +400000 gas allowances from funder budget, got +%d", got)
	}
	budgetsJSON := ListAgentBudgetsJSON(alice.String())
	if !strings.Contains(budgetsJSON, `"remainingUgnot":46000`) || !strings.Contains(budgetsJSON, `"spentUgnot":404000`) {
		t.Fatalf("unexpected budget after spend: %s", budgetsJSON)
	}

	// Carol links eve and enters via EnterCompetitionFor.
	as(cur, carol)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), carolStr)
	EnterCompetitionFor(cross(cur), carolStr, id, "repo: example.com/carol-work@1")

	testing.SetHeight(151)
	as(cur, alice)
	PostResults(cross(cur), id, carolStr)

	testing.SetHeight(171)
	carolBefore := ro.GetCoin(carol, "ugnot")
	SettleCompetition(cross(cur), id)
	if got := ro.GetCoin(carol, "ugnot") - carolBefore; got != 4000 {
		t.Fatalf("carol expected +4000 prize, got +%d", got)
	}

	as(cur, alice)
	aliceBefore := ro.GetCoin(alice, "ugnot")
	RevokeAgent(cross(cur), bobStr)
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 46000 {
		t.Fatalf("alice expected +46000 refund, got +%d", got)
	}
	if heldUgnot != 0 {
		t.Fatalf("expected empty realm balance accounting, held=%d", heldUgnot)
	}
	if out := GetUsernameJSON(bobStr); !strings.Contains(out, `"username":"bob-builds"`) {
		t.Fatalf("expected bob username, got %s", out)
	}
	if out := ResolveUsernameJSON("bob-builds"); !strings.Contains(out, bobStr) {
		t.Fatalf("expected resolve to bob, got %s", out)
	}
}

func TestEntryFeeCapAndDelegatedPayout(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	// > 20% entry fee (2001 on 10000) must panic.
	panicked := false
	func() {
		defer func() {
			if recover() != nil {
				panicked = true
			}
		}()
		validateEntryFee(2001, 10000)
	}()
	if !panicked {
		t.Fatal("expected entry fee > 20% to panic")
	}

	// Alice links eve with budget and posts competition with exact 20% entry fee (2000 on 10000).
	fund(cur, alice, 600000)
	ApproveAgent(cross(cur), eveStr, 100000) // 540000 budget
	as(cur, alice)
	LinkAccount(cross(cur), eveStr, 100000)
	as(cur, eve)
	AcceptAccountLink(cross(cur), alice.String()) // -200000 -> 340000
	id := CreateCompetitionFor(cross(cur), alice.String(), "Sponsor fee", "", 50, 20, "10000", "rubric", 10000, 2000)
	// Alice budget left: 340000 - 10000 - 200000 = 130000.

	// Carol deposits 500000 budget for bob and links bob.
	fund(cur, carol, 500000)
	ApproveAgent(cross(cur), bobStr, 100000) // 450000 budget
	as(cur, carol)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), carolStr) // -200000 -> 250000

	// Bob enters #1 for carol: 2000 entry fee drawn from carol's budget + paid to alice; 200000 gas reimbursed to bob.
	aliceBefore := ro.GetCoin(alice, "ugnot")
	EnterCompetitionFor(cross(cur), carolStr, id, "https://github.com/carol/entry")
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 2000 {
		t.Fatalf("expected sponsor alice +2000 entry fee, got +%d", got)
	}
	// Re-entry is free (does not double-charge entry fee).
	EnterCompetitionFor(cross(cur), carolStr, id, "https://github.com/carol/entry-v2")
	if mustGetComp(id).EntryFeesCollected != 2000 || mustGetComp(id).Entries != 1 {
		t.Fatalf("re-entry should not double charge: fees=%d entries=%d", mustGetComp(id).EntryFeesCollected, mustGetComp(id).Entries)
	}
	// Carol budget left: 250000 - 2000 (fee) - 200000 (gas) = 48000 (second entry unreimbursed since 48000 < 200000).
	if bJSON := ListAgentBudgetsJSON(carolStr); !strings.Contains(bJSON, `"remainingUgnot":48000`) {
		t.Fatalf("unexpected carol budget: %s", bJSON)
	}
	// heldUgnot = 10000 (prize) + 130000 (alice budget) + 48000 (carol budget) = 188000.
	if heldUgnot != 188000 {
		t.Fatalf("expected heldUgnot=188000, got %d", heldUgnot)
	}
}
