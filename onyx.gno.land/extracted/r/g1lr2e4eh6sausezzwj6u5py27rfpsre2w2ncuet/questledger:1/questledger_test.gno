package questledger

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

// Test actors: arbitrary valid bech32 addresses, test-only, no real funds.
var (
	poster  = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	hunter  = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	hunter2 = address("g1wdjkuer9wge97h6lta047h6lta047h6ltfacad")
	other   = address("g1wfjkx6tsd9jkuapjta047h6lta047h6lducc3v")
)

const realmPath = "gno.land/r/g1lr2e4eh6sausezzwj6u5py27rfpsre2w2ncuet/questledger"

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// Staging helpers: each one installs the caller (and the -send envelope for
// PostQuest) and makes the crossing call in its own frame, which is what
// testing.SetRealm requires. PostQuest also credits the realm address with
// the reward, simulating what a real MsgCall -send does before the realm
// body runs.

func postAs(cur realm, who address, title string, reward, deadlineHours int64) int64 {
	coins := chain.NewCoins(chain.NewCoin(Denom, reward))
	testing.IssueCoins(chain.PackageAddress(realmPath), coins)
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(coins)
	id := PostQuest(cross(cur), title, "Do the thing, show proof.", "testing", deadlineHours)
	testing.SetOriginSend(nil)
	return id
}

func claimAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ClaimQuest(cross(cur), id)
}

func proofAs(cur realm, who address, id int64, proof string) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, proof)
}

func approveAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ApproveQuest(cross(cur), id)
}

func rejectAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	RejectProof(cross(cur), id)
}

func cancelAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	CancelQuest(cross(cur), id)
}

func abandonAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	AbandonQuest(cross(cur), id)
}

func reclaimAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	ReclaimExpired(cross(cur), id)
}

// Abort variants: crossing panics are only catchable with revive().
func claimAborts(cur realm, t *testing.T, who address, id int64, label string) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	if r := revive(func() { ClaimQuest(cross(cur), id) }); r == nil {
		t.Fatalf("%s: expected ClaimQuest to abort", label)
	}
}

func approveAborts(cur realm, t *testing.T, who address, id int64, label string) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	if r := revive(func() { ApproveQuest(cross(cur), id) }); r == nil {
		t.Fatalf("%s: expected ApproveQuest to abort", label)
	}
}

func cancelAborts(cur realm, t *testing.T, who address, id int64, label string) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	if r := revive(func() { CancelQuest(cross(cur), id) }); r == nil {
		t.Fatalf("%s: expected CancelQuest to abort", label)
	}
}

func postNoSendAborts(cur realm, t *testing.T, who address) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	if r := revive(func() { PostQuest(cross(cur), "Free quest", "", "testing", 24) }); r == nil {
		t.Fatalf("expected PostQuest without -send to abort")
	}
}

func questByID(id int64) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	return nil
}

// Full happy path: post (escrow) -> claim -> proof -> approve (payout).
func TestPostClaimApprovePaysHunter(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Write a haiku about Quest Ledger", 5000, 48)
	q := questByID(id)
	if q == nil || q.Status != StatusOpen || q.Reward != 5000 || q.Poster != poster {
		t.Fatalf("quest not open after post: %+v", q)
	}
	if !strings.Contains(Render(""), "Write a haiku about Quest Ledger") {
		t.Fatalf("open quest missing from board render")
	}

	claimAs(cur, hunter, id)
	if q.Status != StatusClaimed || q.Hunter != hunter {
		t.Fatalf("quest not claimed by hunter: %+v", q)
	}

	proofAs(cur, hunter, id, "https://example.com/haiku")
	if q.Status != StatusSubmitted || q.Proof == "" {
		t.Fatalf("proof not recorded: %+v", q)
	}

	before := balanceOf(hunter)
	approveAs(cur, poster, id)
	if q.Status != StatusCompleted {
		t.Fatalf("quest not completed: %+v", q)
	}
	if got := balanceOf(hunter) - before; got != 5000 {
		t.Fatalf("hunter payout = %d, want 5000", got)
	}
	if !strings.Contains(Render("leaderboard"), string(hunter)) {
		t.Fatalf("hunter missing from leaderboard")
	}
	// Paying twice must be impossible.
	approveAborts(cur, t, poster, id, "double approve")
}

// Cancel while open refunds the poster in full.
func TestCancelOpenQuestRefundsPoster(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Cancel me", 7000, 24)
	before := balanceOf(poster)
	cancelAs(cur, poster, id)
	if questByID(id).Status != StatusCancelled {
		t.Fatalf("quest not cancelled")
	}
	if got := balanceOf(poster) - before; got != 7000 {
		t.Fatalf("poster refund = %d, want 7000", got)
	}
}

// Double-claim, self-claim and claiming a settled quest are rejected.
func TestClaimGuards(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Guarded quest", 1000, 24)
	claimAborts(cur, t, poster, id, "poster claiming own quest")
	claimAs(cur, hunter, id)
	claimAborts(cur, t, hunter2, id, "double claim")
	// Poster cannot cancel once claimed (no rugging the hunter).
	cancelAborts(cur, t, poster, id, "cancel claimed quest")
	// A stranger cannot approve.
	approveAborts(cur, t, other, id, "approve by non-poster")
}

// Rejection sends the quest back to claimed; hunter resubmits and is paid.
func TestRejectThenResubmit(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Draw the Quest Ledger sign", 3000, 72)
	claimAs(cur, hunter, id)
	proofAs(cur, hunter, id, "https://example.com/draft1")
	rejectAs(cur, poster, id)
	q := questByID(id)
	if q.Status != StatusClaimed || q.Rejections != 1 || q.Proof != "" {
		t.Fatalf("rejection state wrong: %+v", q)
	}
	proofAs(cur, hunter, id, "https://example.com/draft2")
	before := balanceOf(hunter)
	approveAs(cur, poster, id)
	if got := balanceOf(hunter) - before; got != 3000 {
		t.Fatalf("payout after resubmit = %d, want 3000", got)
	}
}

// Abandoning reopens the quest for another hunter.
func TestAbandonReopens(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Abandoned quest", 2000, 24)
	claimAs(cur, hunter, id)
	abandonAs(cur, hunter, id)
	q := questByID(id)
	if q.Status != StatusOpen || q.Hunter != address("") {
		t.Fatalf("quest not reopened: %+v", q)
	}
	claimAs(cur, hunter2, id)
	if q.Hunter != hunter2 {
		t.Fatalf("second hunter could not claim reopened quest")
	}
}

// After the deadline the poster reclaims an unfinished quest, but not one
// with proof already submitted.
func TestReclaimExpired(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Slow quest", 4000, 1)
	claimAs(cur, hunter, id)
	// Move the deadline into the past instead of waiting.
	questByID(id).Deadline = time.Now().Add(-time.Hour)
	before := balanceOf(poster)
	reclaimAs(cur, poster, id)
	if questByID(id).Status != StatusExpired {
		t.Fatalf("quest not expired")
	}
	if got := balanceOf(poster) - before; got != 4000 {
		t.Fatalf("reclaim refund = %d, want 4000", got)
	}

	id2 := postAs(cur, poster, "Delivered quest", 4000, 1)
	claimAs(cur, hunter, id2)
	proofAs(cur, hunter, id2, "https://example.com/done")
	questByID(id2).Deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(nil)
	if r := revive(func() { ReclaimExpired(cross(cur), id2) }); r == nil {
		t.Fatalf("reclaim with submitted proof should abort")
	}
}

// Posting without attaching a reward is rejected.
func TestPostRequiresReward(cur realm, t *testing.T) {
	postNoSendAborts(cur, t, poster)
}

// Render routes: board, detail, leaderboard, unknown page.
func TestRenderRoutes(cur realm, t *testing.T) {
	id := postAs(cur, poster, "Render me", 1234, 24)
	detail := Render("quest/" + itoa(id))
	if !strings.Contains(detail, "Render me") || !strings.Contains(detail, "1234ugnot") {
		t.Fatalf("quest detail render wrong:\n%s", detail)
	}
	if !strings.Contains(Render("all"), "Render me") {
		t.Fatalf("all-quests render missing quest")
	}
	if !strings.Contains(Render("nope"), "Unknown page") {
		t.Fatalf("unknown route should explain itself")
	}
	if LiveEscrow() < 1234 {
		t.Fatalf("live escrow should cover the open quest")
	}
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var digits []byte
	for n > 0 {
		digits = append([]byte{byte('0' + n%10)}, digits...)
		n /= 10
	}
	if neg {
		return "-" + string(digits)
	}
	return string(digits)
}
