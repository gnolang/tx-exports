package questboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk/tavern/v0"
)

// Test fixtures: real bech32 addresses (dev keys; testnet only).
var (
	poster     = address("g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk")
	adventurer = address("g1ppe2kp08pelzc9f59fdyfv0p98alhkqt80lzfd")
	arbiter    = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	stranger   = address("g1jg8mtutu9khhfwc07nj9m5s8vcm9z9t3z5f0v")
)

func resetState() {
	quests = make(map[int]*tavern.Quest)
	nextID = 0
}

// fundRealm gives the realm a big ugnot balance so payouts can be tested.
func fundRealm() {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: tavern.Denom, Amount: 1000000000}})
}


func balanceOf(a address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(a, tavern.Denom)
}


// expectPanic fails the test unless fn panics. It uses revive(), not
// recover(): panics from crossing realm calls are aborts that cross an
// execution boundary, which plain recover() cannot catch. NOTE: state
// mutations made before the panic are NOT rolled back by revive, so
// every expectPanic case below must panic before mutating state
// (all require() guards run first in the realm).
func expectPanic(t *testing.T, name string, fn func()) {
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic in %s, got none", name)
	}
}

func TestCreateQuest(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 5000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	if id != 0 {
		t.Fatalf("expected id 0, got %d", id)
	}
	q := GetQuest(id)
	if q.Title != "Slay the cave rats" {
		t.Fatalf("unexpected title %q", q.Title)
	}
	if q.Poster != poster || q.Arbiter != arbiter {
		t.Fatalf("poster/arbiter mismatch")
	}
	if q.Reward != 5000 || q.Status != tavern.StatusOpen {
		t.Fatalf("reward/status mismatch: %d %s", q.Reward, q.Status)
	}
	if q.Adventurer != "" || q.Proof != "" {
		t.Fatalf("new quest must have no adventurer/proof")
	}
	if QuestCount() != 1 || EscrowLocked() != 5000 {
		t.Fatalf("count/locked mismatch: %d %d", QuestCount(), EscrowLocked())
	}
	if EscrowBalance() < 5000 {
		t.Fatalf("realm balance too low: %d", EscrowBalance())
	}
}

func TestCreateQuestValidation(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	// zero reward
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 0}})
	expectPanic(t, "zero reward", func() {
		CreateQuest(cross(cur), "T", "D", arbiter, 24)
	})
	// empty title
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	expectPanic(t, "empty title", func() {
		CreateQuest(cross(cur), "   ", "D", arbiter, 24)
	})
	// deadline too short / too long
	expectPanic(t, "deadline 0", func() {
		CreateQuest(cross(cur), "T", "D", arbiter, 0)
	})
	expectPanic(t, "deadline 721h", func() {
		CreateQuest(cross(cur), "T", "D", arbiter, 721)
	})
	// poster as own arbiter
	expectPanic(t, "self arbiter", func() {
		CreateQuest(cross(cur), "T", "D", poster, 24)
	})
	// no arbiter
	expectPanic(t, "empty arbiter", func() {
		CreateQuest(cross(cur), "T", "D", "", 24)
	})
	if QuestCount() != 0 {
		t.Fatalf("failed creates must not add quests, count=%d", QuestCount())
	}
}

func TestClaimAndSubmit(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 5000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)

	// poster cannot claim their own quest
	testing.SetRealm(testing.NewUserRealm(poster))
	expectPanic(t, "poster self-claim", func() { ClaimQuest(cross(cur), id) })

	// adventurer claims
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	q := GetQuest(id)
	if q.Status != tavern.StatusClaimed || q.Adventurer != adventurer {
		t.Fatalf("claim failed: %s %s", q.Status, q.Adventurer)
	}

	// second claim must fail
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, "double claim", func() { ClaimQuest(cross(cur), id) })

	// only the claimer can submit proof
	expectPanic(t, "stranger proof", func() { SubmitProof(cross(cur), id, "done") })
	testing.SetRealm(testing.NewUserRealm(adventurer))
	SubmitProof(cross(cur), id, "https://example.com/proof")
	q = GetQuest(id)
	if q.Status != tavern.StatusSubmitted || q.Proof != "https://example.com/proof" {
		t.Fatalf("submit failed: %s %q", q.Status, q.Proof)
	}

	// empty proof must fail (fresh quest)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	id2 := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id2)
	expectPanic(t, "empty proof", func() { SubmitProof(cross(cur), id2, "  ") })
}

func TestConfirmCompletePaysAdventurer(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 5000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "proof-link")

	before := balanceOf(adventurer)
	testing.SetRealm(testing.NewUserRealm(poster))
	ConfirmComplete(cross(cur), id)
	after := balanceOf(adventurer)
	if after-before != 5000 {
		t.Fatalf("adventurer should gain 5000, gained %d", after-before)
	}
	q := GetQuest(id)
	if q.Status != tavern.StatusResolved {
		t.Fatalf("expected Resolved, got %s", q.Status)
	}
	if EscrowLocked() != 0 {
		t.Fatalf("escrow should be empty, locked=%d", EscrowLocked())
	}
	// confirm twice must fail
	expectPanic(t, "double confirm", func() { ConfirmComplete(cross(cur), id) })
}

func TestRejectProofAllowsResubmit(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 5000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "weak proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	RejectProof(cross(cur), id)
	q := GetQuest(id)
	if q.Status != tavern.StatusClaimed || q.Proof != "" {
		t.Fatalf("reject failed: %s %q", q.Status, q.Proof)
	}
	testing.SetRealm(testing.NewUserRealm(adventurer))
	SubmitProof(cross(cur), id, "better proof")
	if GetQuest(id).Status != tavern.StatusSubmitted {
		t.Fatalf("resubmit failed")
	}
}

func TestClaimTimeout(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 7000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 1) // 1h deadline
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "proof")

	// too early: must fail
	expectPanic(t, "early timeout claim", func() { ClaimTimeout(cross(cur), id) })

	// advance past deadline: 1h = 720 blocks at 5s/block
	testing.SkipHeights(721)
	before := balanceOf(adventurer)
	ClaimTimeout(cross(cur), id)
	after := balanceOf(adventurer)
	if after-before != 7000 {
		t.Fatalf("timeout should pay 7000, paid %d", after-before)
	}
	if GetQuest(id).Status != tavern.StatusResolved {
		t.Fatalf("expected Resolved after timeout")
	}
}

func TestReclaimExpired(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 3000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 1)
	testing.SkipHeights(721) // past deadline, never claimed
	before := balanceOf(poster)
	testing.SetRealm(testing.NewUserRealm(poster))
	ReclaimExpired(cross(cur), id)
	after := balanceOf(poster)
	if after-before != 3000 {
		t.Fatalf("reclaim should refund 3000, refunded %d", after-before)
	}
	if GetQuest(id).Status != tavern.StatusRefunded {
		t.Fatalf("expected Refunded")
	}

	// not expired yet: must fail
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	id2 := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(poster))
	expectPanic(t, "early reclaim", func() { ReclaimExpired(cross(cur), id2) })
}

func TestCancelQuest(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 2000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	before := balanceOf(poster)
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelQuest(cross(cur), id)
	after := balanceOf(poster)
	if after-before != 2000 {
		t.Fatalf("cancel should refund 2000, refunded %d", after-before)
	}
	if GetQuest(id).Status != tavern.StatusCancelled {
		t.Fatalf("expected Cancelled")
	}

	// cannot cancel a claimed quest
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	id2 := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(poster))
	expectPanic(t, "cancel claimed", func() { CancelQuest(cross(cur), id2) })
}

func TestDisputeFlow(cur realm, t *testing.T) {
	resetState()
	fundRealm()

	// dispute -> arbiter pays adventurer
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 4000}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	OpenDispute(cross(cur), id)
	if GetQuest(id).Status != tavern.StatusDisputed {
		t.Fatalf("expected Disputed")
	}
	// non-arbiter cannot resolve
	testing.SetRealm(testing.NewUserRealm(poster))
	expectPanic(t, "poster resolve", func() { ResolveDispute(cross(cur), id, true) })
	testing.SetRealm(testing.NewUserRealm(arbiter))
	before := balanceOf(adventurer)
	ResolveDispute(cross(cur), id, true)
	if balanceOf(adventurer)-before != 4000 {
		t.Fatalf("arbiter should pay adventurer 4000")
	}
	if GetQuest(id).Status != tavern.StatusResolved {
		t.Fatalf("expected Resolved")
	}

	// dispute -> arbiter refunds poster
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 6000}})
	id2 := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(adventurer))
	OpenDispute(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	beforePoster := balanceOf(poster)
	ResolveDispute(cross(cur), id2, false)
	if balanceOf(poster)-beforePoster != 6000 {
		t.Fatalf("arbiter should refund poster 6000")
	}
	if GetQuest(id2).Status != tavern.StatusRefunded {
		t.Fatalf("expected Refunded")
	}
}

func TestGetQuestReturnsCopy(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	id := CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	q := GetQuest(id)
	q.Title = "MUTATED"
	q.Reward = 999999
	if GetQuest(id).Title != "Slay the cave rats" {
		t.Fatalf("GetQuest must return a copy, stored title changed")
	}
	if GetQuest(id).Reward != 100 {
		t.Fatalf("GetQuest must return a copy, stored reward changed")
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	fundRealm()
	if !strings.Contains(Render(""), "No quests yet") {
		t.Fatalf("empty board should say no quests")
	}
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 5000}})
	CreateQuest(cross(cur), "Slay the cave rats", "Clear the cellar.", arbiter, 24)
	// second quest with markdown-hostile title
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: tavern.Denom, Amount: 100}})
	CreateQuest(cross(cur), "# Hack [link](http://evil)", "Desc *bold* | table", arbiter, 24)

	board := Render("")
	if !strings.Contains(board, "Slay the cave rats") {
		t.Fatalf("board missing quest title")
	}
	if !strings.Contains(board, "5000 ugnot") || !strings.Contains(board, "Open") {
		t.Fatalf("board missing reward/status")
	}
	if strings.Contains(board, "[link](http://evil)") {
		t.Fatalf("board must escape markdown in titles")
	}
	if !strings.Contains(board, "\\[link\\]") {
		t.Fatalf("board should contain escaped title, got:\n%s", board)
	}
	if !strings.Contains(board, "5100 ugnot") {
		t.Fatalf("board escrow total should be 5100, got:\n%s", board)
	}

	detail := Render("/0")
	if !strings.Contains(detail, "Clear the cellar.") {
		t.Fatalf("detail missing description")
	}
	if !strings.Contains(detail, "24") && !strings.Contains(detail, "Deadline") {
		t.Fatalf("detail missing deadline")
	}
	if !strings.Contains(Render("/99"), "not found") {
		t.Fatalf("unknown quest should render not found")
	}
	if !strings.Contains(Render("abc"), "not found") {
		t.Fatalf("bad path should render not found")
	}
}
