// Tests for the Tavern Board realm.
//
// The test harness stages direct EOA calls with testing.SetRealm +
// testing.SetOriginCaller + testing.SetOriginSend, and mirrors the -send
// envelope into the realm's bank with testing.IssueCoins, the way the
// chain lands the coins at the realm address before the function body
// runs — the same pattern the Day-1 escrow spike proved.
//
// Only success paths and state assertions live here. Gno panics are NOT
// recoverable with defer/recover inside a _test.gno (v1.8.1: the panic
// escapes the test runner and aborts the whole suite — verified in the
// spike), so guard behaviour (approve by a non-poster, second claim,
// submit by a non-claimer, wrong -send amount) is proven instead on
// the live gnodev devnet, where a failing call is a failed transaction,
// not a crashed test run. See BUILD-REPORT.md.
//
// Expiry tests manipulate quest timestamps directly (white-box): the
// test VM has no clock control, and the time source itself
// (time.Now().Unix()) was already proven by the spike. What these tests
// prove is the lazy-expiry code path given an expired timestamp.
//
// Test addresses are the local dev-only gnokey keys tavern-alice /
// tavern-bob created for the Day 2-3 build, plus a third stdlib-example address
// (carol) used only for re-claims. No real funds, no mainnet use.
package tavernboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

var (
	alice = address("g14e3rntrcvfuzlnue6dyjaf3u4frsvagxgat5sp")
	bob   = address("g1mg48vygqr5vhadqflgqd9mzy2ffefux5afef05")
	carol = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func coins(n int64) chain.Coins {
	return chain.Coins{chain.NewCoin(denom, n)}
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func futureDeadline() int64 {
	return time.Now().Unix() + 7*24*60*60
}

// NOTE (v1.8.1 gotcha, proven by probe 10 Des): SetRealm /
// SetOriginCaller / SetOriginSend only affect the frame they are called
// in. The staging calls and the cross() call MUST live in the same
// function body — delegating staging to a sub-helper silently drops it,
// and the crossed call then sees a fixed framework realm instead of the
// user (Previous().IsUserCall() == false). So every helper below inlines
// its staging; do not factor it out again.
// postAs posts a quest as `from` with -send `reward`, landing the coins
// in the realm bank, and returns the new quest id.
func postAs(cur realm, from address, title string, reward int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(coins(reward))
	testing.IssueCoins(self(), coins(reward))
	id := PostQuest(cross(cur), title, "test quest", reward, futureDeadline())
	testing.SetOriginSend(nil)
	return id
}

func claimAs(cur realm, from address, id int) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return ClaimQuest(cross(cur), id)
}

func submitAs(cur realm, from address, id int, proof string) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return SubmitProof(cross(cur), id, proof)
}

func approveAs(cur realm, from address, id int) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return ApproveProof(cross(cur), id)
}

func rejectAs(cur realm, from address, id int) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return RejectProof(cross(cur), id)
}

func cancelAs(cur realm, from address, id int) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return CancelQuest(cross(cur), id)
}

func expireAs(cur realm, from address, id int) string {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return ExpireQuest(cross(cur), id)
}

// TestLifecycleFull is the core board proof: post -> claim -> submit ->
// approve -> the claimer is paid exactly the reward, the realm balance
// returns, and the quest is Completed with all fields recorded.
func TestLifecycleFull(cur realm, t *testing.T) {
	const reward int64 = 1000000 // 1 GNOT in ugnot

	realmBefore := RealmBalance()
	bobBefore := balanceOf(bob)

	id := postAs(cur, alice, "Write the tavern guide", reward)
	if RealmBalance() != realmBefore+reward {
		t.Fatalf("realm balance after post: got %d, want %d", RealmBalance(), realmBefore+reward)
	}
	q := GetQuest(int(id))
	if q.Poster != alice || q.Reward != reward || q.Status != statusOpen {
		t.Fatalf("quest after post: %+v", q)
	}
	if q.Deadline <= time.Now().Unix() {
		t.Fatalf("quest deadline not in the future: %d", q.Deadline)
	}

	if st := claimAs(cur, bob, int(id)); st != statusClaimed {
		t.Fatalf("claim status: got %q, want %q", st, statusClaimed)
	}
	q = GetQuest(int(id))
	if q.Claimer != bob || q.ClaimDeadline <= time.Now().Unix() {
		t.Fatalf("quest after claim: %+v", q)
	}

	if st := submitAs(cur, bob, int(id), "https://example.com/proof"); st != statusSubmitted {
		t.Fatalf("submit status: got %q, want %q", st, statusSubmitted)
	}
	if GetQuest(int(id)).ProofURL != "https://example.com/proof" {
		t.Fatalf("proof URL not recorded")
	}

	if st := approveAs(cur, alice, int(id)); st != statusCompleted {
		t.Fatalf("approve status: got %q, want %q", st, statusCompleted)
	}
	if RealmBalance() != realmBefore {
		t.Fatalf("realm balance after approve: got %d, want %d", RealmBalance(), realmBefore)
	}
	if balanceOf(bob) != bobBefore+reward {
		t.Fatalf("bob balance after approve: got %d, want %d", balanceOf(bob), bobBefore+reward)
	}
	if GetQuest(int(id)).Status != statusCompleted {
		t.Fatalf("quest status after approve: got %q", GetQuest(int(id)).Status)
	}
}

// TestCancelRefund proves post -> cancel refunds the poster in full.
func TestCancelRefund(cur realm, t *testing.T) {
	const reward int64 = 500000

	testing.IssueCoins(alice, coins(1000000))
	aliceBefore := balanceOf(alice)
	realmBefore := RealmBalance()

	id := postAs(cur, alice, "Paint the tavern sign", reward)
	if RealmBalance() != realmBefore+reward {
		t.Fatalf("realm balance after post: got %d, want %d", RealmBalance(), realmBefore+reward)
	}
	if st := cancelAs(cur, alice, int(id)); st != statusCancelled {
		t.Fatalf("cancel status: got %q, want %q", st, statusCancelled)
	}
	if RealmBalance() != realmBefore {
		t.Fatalf("realm balance after cancel: got %d, want %d", RealmBalance(), realmBefore)
	}
	if balanceOf(alice) != aliceBefore+reward {
		t.Fatalf("alice balance after cancel: got %d, want %d", balanceOf(alice), aliceBefore+reward)
	}
}

// TestRejectAndResubmit proves reject returns the quest to Claimed with
// the proof cleared, the same claimer can submit new proof, and the
// approve then pays out exactly.
func TestRejectAndResubmit(cur realm, t *testing.T) {
	const reward int64 = 300000

	realmBefore := RealmBalance()
	bobBefore := balanceOf(bob)

	id := postAs(cur, alice, "Brew the house ale", reward)
	claimAs(cur, bob, int(id))
	submitAs(cur, bob, int(id), "https://example.com/first-try")
	if st := rejectAs(cur, alice, int(id)); st != statusClaimed {
		t.Fatalf("reject status: got %q, want %q", st, statusClaimed)
	}
	q := GetQuest(int(id))
	if q.ProofURL != "" || q.Claimer != bob {
		t.Fatalf("quest after reject: %+v", q)
	}
	submitAs(cur, bob, int(id), "https://example.com/second-try")
	if st := approveAs(cur, alice, int(id)); st != statusCompleted {
		t.Fatalf("approve status: got %q, want %q", st, statusCompleted)
	}
	if RealmBalance() != realmBefore {
		t.Fatalf("realm balance after approve: got %d, want %d", RealmBalance(), realmBefore)
	}
	if balanceOf(bob) != bobBefore+reward {
		t.Fatalf("bob balance after approve: got %d, want %d", balanceOf(bob), bobBefore+reward)
	}
}

// TestClaimExpiryLazy proves a lapsed claim returns the quest to Open
// (via ExpireQuest) and a different user can then claim it.
func TestClaimExpiryLazy(cur realm, t *testing.T) {
	id := postAs(cur, alice, "Sweep the cellar", 200000)
	claimAs(cur, bob, int(id))

	// White-box: move the claim deadline into the past.
	q := quests[int(id)]
	q.ClaimDeadline = time.Now().Unix() - 1
	quests[int(id)] = q

	if st := expireAs(cur, alice, int(id)); st != statusOpen {
		t.Fatalf("expire status: got %q, want %q", st, statusOpen)
	}
	q = GetQuest(int(id))
	if q.Claimer != "" || q.Status != statusOpen {
		t.Fatalf("quest after claim expiry: %+v", q)
	}
	if st := claimAs(cur, carol, int(id)); st != statusClaimed {
		t.Fatalf("re-claim status: got %q, want %q", st, statusClaimed)
	}
	if GetQuest(int(id)).Claimer != carol {
		t.Fatalf("claimer after re-claim: got %q, want carol", GetQuest(int(id)).Claimer)
	}
}

// TestDeadlineExpiryRefund proves a quest whose deadline passed while
// Open is refunded to the poster by ExpireQuest.
func TestDeadlineExpiryRefund(cur realm, t *testing.T) {
	const reward int64 = 400000

	testing.IssueCoins(alice, coins(1000000))
	aliceBefore := balanceOf(alice)
	realmBefore := RealmBalance()

	id := postAs(cur, alice, "Tune the old piano", reward)

	// White-box: move the quest deadline into the past.
	q := quests[int(id)]
	q.Deadline = time.Now().Unix() - 1
	quests[int(id)] = q

	if st := expireAs(cur, bob, int(id)); st != statusCancelled {
		t.Fatalf("expire status: got %q, want %q", st, statusCancelled)
	}
	if RealmBalance() != realmBefore {
		t.Fatalf("realm balance after expiry refund: got %d, want %d", RealmBalance(), realmBefore)
	}
	if balanceOf(alice) != aliceBefore+reward {
		t.Fatalf("alice balance after expiry refund: got %d, want %d", balanceOf(alice), aliceBefore+reward)
	}
}

// TestListQuests proves the status filter returns only matching quests.
func TestListQuests(cur realm, t *testing.T) {
	id := postAs(cur, alice, "List filter quest", 100000)
	open := ListQuests(statusOpen)
	if !strings.Contains(open, "List filter quest") {
		t.Fatalf("ListQuests(Open) missing quest: %q", open)
	}
	done := ListQuests(statusCompleted)
	if strings.Contains(done, "List filter quest") {
		t.Fatalf("ListQuests(Completed) should not contain an open quest: %q", done)
	}
	claimAs(cur, bob, int(id))
	claimed := ListQuests(statusClaimed)
	if !strings.Contains(claimed, "List filter quest") {
		t.Fatalf("ListQuests(Claimed) missing quest: %q", claimed)
	}
}

// TestRender proves the gnoweb page renders the board: title, table
// header, quest titles and their current statuses.
func TestRender(cur realm, t *testing.T) {
	id1 := postAs(cur, alice, "Render open quest", 100000)
	id2 := postAs(cur, alice, "Render claimed quest", 200000)
	claimAs(cur, bob, int(id2))

	out := Render("")
	if !strings.Contains(out, "Tavern Board") {
		t.Fatalf("Render missing title: %q", out)
	}
	if !strings.Contains(out, "| ID | Title | Reward | Status |") {
		t.Fatalf("Render missing table header: %q", out)
	}
	if !strings.Contains(out, "Render open quest") || !strings.Contains(out, "Render claimed quest") {
		t.Fatalf("Render missing quest titles: %q", out)
	}
	if !strings.Contains(out, statusOpen) || !strings.Contains(out, statusClaimed) {
		t.Fatalf("Render missing statuses: %q", out)
	}
	_ = id1
}
