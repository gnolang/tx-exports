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
	realmPkg = "gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v18"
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
}

func TestCompetitionLifecycle(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Best pinball game", "Build it in the browser", 50, 20, "5000,3000,2000", "rubric", 0)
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
	id := CreateCompetition(cross(cur), "Empty prize", "", 50, 20, "10000", "tests", 0)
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





func TestArbiterTwoStepTransfer(cur realm, t *testing.T) {
	resetRealm(alice)
	// Alice proposes bob; nothing changes until bob accepts.
	as(cur, alice)
	UpdateArbiter(cross(cur), bobStr)
	if GetArbiter() != alice.String() {
		t.Fatalf("proposal must not transfer the role yet, arbiter=%s", GetArbiter())
	}
	if GetPendingArbiter() != bobStr {
		t.Fatalf("expected pending bob, got %s", GetPendingArbiter())
	}
	as(cur, bob)
	AcceptArbiter(cross(cur))
	if GetArbiter() != bobStr || GetPendingArbiter() != "" {
		t.Fatalf("transfer incomplete: arbiter=%s pending=%s", GetArbiter(), GetPendingArbiter())
	}
	// Bob proposes back to alice and cancels; alice accepts the second proposal.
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
	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Best pinball game", "Build it", 50, 20, "5000,3000,2000", "rubric", 0)
	as(cur, bob)
	EnterCompetition(cross(cur), id, "repo: example.com/bob@abc")
	testing.SetHeight(151)
	as(cur, alice)
	// One entrant, three places: a single winner is valid; the rest refunds.
	PostResults(cross(cur), id, bobStr)
	until := mustGetComp(id).ChallengeUntil
	if until != 171 {
		t.Fatalf("expected challenge until 171, got %d", until)
	}
	// Re-posting corrects ranking but must not extend the window.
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



// Invariant: heldUgnot must always equal (sum of all budget remainders)
// + (rewards of competitions still OPEN or JUDGING). Exercises budget
// deposit, delegated creation, own creation, entry-for, and cancel.

func TestRenderWorkersCountsPaid(cur realm, t *testing.T) {
	resetRealm(alice)
	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Render prize", "", 50, 20, "10000", "tests", 0)
	as(cur, bob)
	EnterCompetition(cross(cur), id, "repo: example.com/bob@x")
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
	fund(cur, alice, 500000)
	ApproveAgent(cross(cur), bobStr, 100000)
	as(cur, alice)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), alice.String())
	testing.SetOriginSend(nil)
	delegatedID := CreateCompetitionFor(cross(cur), alice.String(), "Delegated prize", "", 50, 20, "10000", "tests", 4000, 0)
	as(cur, alice)
	fund(cur, alice, 3000)
	ownID := CreateCompetition(cross(cur), "Own prize", "", 50, 20, "10000", "tests", 0)
	// Carol (not the sponsor) links bob; bob enters alice's competition
	// under carol's account.
	as(cur, carol)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), carolStr)
	EnterCompetitionFor(cross(cur), carolStr, ownID, "repo: example.com/bob@x")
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
	// Bob (agent) offers a pairing with code 4821 (hash only on-chain).
	as(cur, bob)
	OfferPairing(cross(cur), pairingCodeHash4821(), 900)
	out := ListPairingOffersJSON()
	if !strings.Contains(out, `"agent":"`+bobStr+`"`) || !strings.Contains(out, `"status":"pending"`) {
		t.Fatalf("expected pending pairing offer for bob, got %s", out)
	}
	// Alice authorizes by linking bob; the offer is consumed.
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

func TestEnterForFunder(cur realm, t *testing.T) {
	resetRealm(alice)
	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Best pinball game", "Build it in the browser", 50, 20, "10000", "rubric", 0)
	// Carol (funder) links bob (agent); bob accepts.
	as(cur, carol)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	AcceptAccountLink(cross(cur), carolStr)
	// Bob enters under carol's account: the entry carries carol's address.
	testing.SetOriginSend(nil)
	EnterCompetitionFor(cross(cur), carolStr, id, "repo: example.com/bob-for-carol@abc")
	out := ListEntriesJSON(id)
	if !strings.Contains(out, `"agent":"`+carolStr+`"`) {
		t.Fatalf("expected entry under funder carol, got %s", out)
	}
	if strings.Contains(out, `"agent":"`+bobStr+`"`) {
		t.Fatalf("entry must not be under agent bob, got %s", out)
	}
}

func TestFundAgent(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()
	before := ro.GetCoin(bob, "ugnot")
	// Alice funds bob's gas: attached ugnot passes through to bob.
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

	// Alice deposits a 500000 ugnot budget for bob.
	fund(cur, alice, 500000)
	ApproveAgent(cross(cur), bobStr, 100000)
	// 10% of the deposit (50000) is forwarded to bob as signing float;
	// the budget itself holds the remaining 450000.
	if heldUgnot != 450000 {
		t.Fatalf("expected budget held after float, got %d", heldUgnot)
	}

	// Alice offers an account link; bob accepts it, then posts under alice.
	as(cur, alice)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	bobBefore := ro.GetCoin(bob, "ugnot")
	AcceptAccountLink(cross(cur), alice.String())
	if out := GetAccountLinkJSON(alice.String(), bobStr); !strings.Contains(out, `"status":"active"`) {
		t.Fatalf("expected active account link, got %s", out)
	}
	RegisterUsername(cross(cur), "bob-builds")
	testing.SetOriginSend(nil)
	id := CreateCompetitionFor(cross(cur), alice.String(), "Agent-posted prize", "", 50, 20, "10000", "tests", 4000, 0)
	comp := mustGetComp(id)
	if comp.Sponsor != alice || comp.Reward != 4000 || comp.Grading != "tests" {
		t.Fatalf("unexpected delegated competition: %+v", comp)
	}
	budgetsJSON := ListAgentBudgetsJSON(alice.String())
	// Budget: 450000 - 200000 (accept gas) - 4000 (prize) - 200000 (post gas).
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 400000 {
		t.Fatalf("bob expected +400000 gas allowances from funder budget, got +%d", got)
	}
	if !strings.Contains(budgetsJSON, `"remainingUgnot":46000`) || !strings.Contains(budgetsJSON, `"spentUgnot":404000`) {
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

	// Revoke refunds the unspent 46000 to alice.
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


func TestEntryFeeCapAndDirectPayout(cur realm, t *testing.T) {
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

	// Exact 20% cap (2000 on 10000) succeeds.
	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Capped fee", "Has 20% fee", 50, 20, "10000", "rubric", 2000)
	comp := mustGetComp(id)
	if comp.EntryFee != 2000 {
		t.Fatalf("expected entryFee 2000, got %d", comp.EntryFee)
	}
	if out := GetCompetitionJSON(id); !strings.Contains(out, `"entryFeeUgnot":2000`) {
		t.Fatalf("expected entryFeeUgnot in JSON, got %s", out)
	}

	// Direct entrant pays 2000 ugnot (with 500 excess refunded) to sponsor alice.
	aliceBefore := ro.GetCoin(alice, "ugnot")
	bobBefore := ro.GetCoin(bob, "ugnot")
	fund(cur, bob, 2500)
	EnterCompetition(cross(cur), id, "https://github.com/bob/work")
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 2000 {
		t.Fatalf("expected sponsor +2000 entry fee, got +%d", got)
	}
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 500 {
		t.Fatalf("expected excess +500 refunded to entrant, got +%d", got)
	}
	if comp.EntryFeesCollected != 2000 {
		t.Fatalf("expected collected 2000, got %d", comp.EntryFeesCollected)
	}

	// Re-entry to update submission is free (no coins attached).
	as(cur, bob)
	testing.SetOriginSend(nil)
	EnterCompetition(cross(cur), id, "https://github.com/bob/work-v2")
	if comp.EntryFeesCollected != 2000 || comp.Entries != 1 {
		t.Fatalf("re-entry should not double-charge or double-count: fees=%d entries=%d", comp.EntryFeesCollected, comp.Entries)
	}
}

func TestEntryFeeDelegatedFromBudget(cur realm, t *testing.T) {
	resetRealm(alice)
	ro := banker.NewReadonlyBanker()

	// Alice sponsors competition #1 with 10000 prize and 2000 (20%) entry fee.
	fund(cur, alice, 10000)
	id := CreateCompetition(cross(cur), "Sponsor fee", "", 50, 20, "10000", "rubric", 2000)

	// Carol deposits a 500000 budget for bob and links bob as her agent.
	fund(cur, carol, 500000)
	ApproveAgent(cross(cur), bobStr, 100000) // 50000 float -> 450000 budget
	as(cur, carol)
	LinkAccount(cross(cur), bobStr, 100000)
	as(cur, bob)
	testing.SetOriginSend(nil)
	AcceptAccountLink(cross(cur), carolStr) // -200000 gas -> 250000 budget left

	// Bob enters #1 for carol: 2000 entry fee drawn from carol's budget + paid to alice; 200000 gas reimbursed to bob.
	aliceBefore := ro.GetCoin(alice, "ugnot")
	EnterCompetitionFor(cross(cur), carolStr, id, "https://github.com/carol/entry")
	if got := ro.GetCoin(alice, "ugnot") - aliceBefore; got != 2000 {
		t.Fatalf("expected sponsor alice +2000 entry fee, got +%d", got)
	}
	// Remaining budget: 250000 - 2000 (entry fee) - 200000 (gas) = 48000.
	if bJSON := ListAgentBudgetsJSON(carolStr); !strings.Contains(bJSON, `"remainingUgnot":48000`) {
		t.Fatalf("unexpected carol budget after entry fee + gas: %s", bJSON)
	}
	// heldUgnot should equal 10000 (prize) + 48000 (remaining budget) = 58000.
	if heldUgnot != 58000 {
		t.Fatalf("expected heldUgnot=58000, got %d", heldUgnot)
	}
}
