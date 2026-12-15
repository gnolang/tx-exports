package tavernquestsescrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const pkgPath = "gno.land/r/g1lul4uttz20xzegwewaqlvzagpawquqvwj48hyu/tavernquestsescrow"

var (
	posterAddr  = address("g1lul4uttz20xzegwewaqlvzagpawquqvwj48hyu")
	claimerAddr = address("g1572jlxwma3kfsstad9kvupanu4zuwmr05vq8l4")
	arbiterAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	sponsorAddr = address("g1x7ud67jym95qh9zf0swmq6ck07s3ly3lksxc5n")
	realmAddr   = chain.PackageAddress(pkgPath)
	fakeNow     int64
)

func resetBoard() {
	quests = nil
	events = nil
	reputation = map[address]int64{}
	earned = map[address]int64{}
	completed = map[address]int64{}
	nextID = 1
	totalLocked = 0
	totalPaidOut = 0
	totalRefunded = 0
	fakeNow = 1700000000
	nowUnix = func() int64 { return fakeNow }
	testing.SetOriginSend(nil)
}

// attach simulates a MsgCall -send: coins land at the realm address
// before the call, and the envelope reports them.
func attachCoins(amount int64) {
	coins := chain.NewCoins(chain.NewCoin(Denom, amount))
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	// Panics crossing a realm boundary cannot be caught by defer/recover;
	// revive is the boundary-aware test builtin for exactly this.
	if revive(fn) == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func postAs(cur realm, amount int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	attachCoins(amount)
	id := PostQuest(cross(cur), "Slay the CSS goblin", "It haunts the stylesheet.", 50, arbiterAddr.String(), 48, 24)
	testing.SetOriginSend(nil)
	return id
}

func claimAndSubmit(cur realm, id uint64) {
	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/proof/1")
}

func TestEscrowApprovePaysClaimerOnce(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 1000000)
	if got := GetEscrowLocked(id); got != 1000000 {
		t.Fatalf("escrow = %d, want 1000000", got)
	}
	if got := GetTotalLocked(); got != 1000000 {
		t.Fatalf("totalLocked = %d, want 1000000", got)
	}
	claimAndSubmit(cur, id)

	before := balanceOf(claimerAddr)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveQuest(cross(cur), id)
	if got := balanceOf(claimerAddr) - before; got != 1000000 {
		t.Fatalf("claimer paid %d, want 1000000", got)
	}
	if got := GetEscrowLocked(id); got != 0 {
		t.Fatalf("escrow after approve = %d, want 0", got)
	}
	if got := GetReputation(claimerAddr); got != 50 {
		t.Fatalf("reputation = %d, want 50", got)
	}
	if got := GetEarned(claimerAddr); got != 1000000 {
		t.Fatalf("earned = %d, want 1000000", got)
	}
	// Anti-double-pay: every second settlement path must panic.
	mustPanic(t, "approve twice", func() { ApproveQuest(cross(cur), id) })
	mustPanic(t, "auto-release after approve", func() {
		fakeNow += 100 * 3600
		AutoRelease(cross(cur), id)
	})
	if got := GetTotalLocked(); got != 0 {
		t.Fatalf("totalLocked after settle = %d, want 0", got)
	}
	if got := GetTotalPaidOut(); got != 1000000 {
		t.Fatalf("totalPaidOut = %d, want 1000000", got)
	}
}

func TestSponsorTopUpAndCancelRefundsEveryone(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 400000)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	attachCoins(600000)
	SponsorQuest(cross(cur), id)
	testing.SetOriginSend(nil)
	if got := GetEscrowLocked(id); got != 1000000 {
		t.Fatalf("escrow after sponsor = %d, want 1000000", got)
	}

	posterBefore := balanceOf(posterAddr)
	sponsorBefore := balanceOf(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CancelQuest(cross(cur), id)
	if got := balanceOf(posterAddr) - posterBefore; got != 400000 {
		t.Fatalf("poster refunded %d, want 400000", got)
	}
	if got := balanceOf(sponsorAddr) - sponsorBefore; got != 600000 {
		t.Fatalf("sponsor refunded %d, want 600000", got)
	}
	if got := GetTotalLocked(); got != 0 {
		t.Fatalf("totalLocked = %d, want 0", got)
	}
	if got := GetTotalRefunded(); got != 1000000 {
		t.Fatalf("totalRefunded = %d, want 1000000", got)
	}
	mustPanic(t, "cancel twice", func() { CancelQuest(cross(cur), id) })
}

func TestAutoReleaseAfterReviewWindow(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 500000)
	claimAndSubmit(cur, id)

	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	mustPanic(t, "auto-release too early", func() { AutoRelease(cross(cur), id) })

	fakeNow += 25 * 3600 // review window is 24h
	before := balanceOf(claimerAddr)
	AutoRelease(cross(cur), id)
	if got := balanceOf(claimerAddr) - before; got != 500000 {
		t.Fatalf("auto-release paid %d, want 500000", got)
	}
	if q := findQuest(id); q.Status != StatusCompleted {
		t.Fatalf("status = %v, want COMPLETED", q.Status)
	}
}

func TestDisputeSplitZeroDust(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 1000003) // odd amount: split must not lose dust
	claimAndSubmit(cur, id)

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	DisputeQuest(cross(cur), id, "proof is incomplete")

	claimerBefore := balanceOf(claimerAddr)
	posterBefore := balanceOf(posterAddr)
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	ResolveDispute(cross(cur), id, 3333)
	claimerGot := balanceOf(claimerAddr) - claimerBefore
	posterGot := balanceOf(posterAddr) - posterBefore
	if claimerGot+posterGot != 1000003 {
		t.Fatalf("split lost dust: claimer %d + poster %d != 1000003", claimerGot, posterGot)
	}
	if claimerGot != 333300 {
		t.Fatalf("claimer share = %d, want 333300", claimerGot)
	}
	mustPanic(t, "resolve twice", func() { ResolveDispute(cross(cur), id, 5000) })
}

func TestExpireRefundsAfterClaimDeadline(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 250000)
	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	ClaimQuest(cross(cur), id)
	mustPanic(t, "expire too early", func() { ExpireQuest(cross(cur), id) })

	fakeNow += 49 * 3600 // claim window is 48h, no proof submitted
	posterBefore := balanceOf(posterAddr)
	ExpireQuest(cross(cur), id)
	if got := balanceOf(posterAddr) - posterBefore; got != 250000 {
		t.Fatalf("poster refunded %d, want 250000", got)
	}
	if q := findQuest(id); q.Status != StatusExpired {
		t.Fatalf("status = %v, want EXPIRED", q.Status)
	}
}

func TestRejectAndResubmit(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 100000)
	claimAndSubmit(cur, id)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	RejectQuest(cross(cur), id, "needs tests")
	if q := findQuest(id); q.Status != StatusClaimed || q.Rejections != 1 {
		t.Fatalf("after reject: %+v", q)
	}
	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	SubmitProof(cross(cur), id, "https://example.com/proof/2")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveQuest(cross(cur), id)
	if got := GetCompletedCount(claimerAddr); got != 1 {
		t.Fatalf("completed = %d, want 1", got)
	}
}

func TestGuards(cur realm, t *testing.T) {
	resetBoard()
	// No escrow attached.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(nil)
	mustPanic(t, "post without escrow", func() {
		PostQuest(cross(cur), "Free quest", "", 10, arbiterAddr.String(), 48, 24)
	})
	// Arbiter == poster.
	attachCoins(1000)
	mustPanic(t, "arbiter is poster", func() {
		PostQuest(cross(cur), "Rigged", "", 10, posterAddr.String(), 48, 24)
	})
	testing.SetOriginSend(nil)

	id := postAs(cur, 100000)
	// Self-claim and arbiter-claim.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "claim own quest", func() { ClaimQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	mustPanic(t, "arbiter claims", func() { ClaimQuest(cross(cur), id) })
	// Double claim.
	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	ClaimQuest(cross(cur), id)
	mustPanic(t, "claim twice", func() { ClaimQuest(cross(cur), id) })
	// Approve before proof, approve by non-poster.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "approve before proof", func() { ApproveQuest(cross(cur), id) })
	SubmitProofAsClaimer(cur, id)
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	mustPanic(t, "dispute by arbiter", func() {
		DisputeQuest(cross(cur), id, "not my call")
	})
	// Coins attached to a non-payable call are rejected.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	attachCoins(1)
	mustPanic(t, "approve with coins attached", func() { ApproveQuest(cross(cur), id) })
	testing.SetOriginSend(nil)
}

func SubmitProofAsClaimer(cur realm, id uint64) {
	testing.SetRealm(testing.NewUserRealm(claimerAddr))
	SubmitProof(cross(cur), id, "https://example.com/proof/guard")
}

func TestRenderAndActivityLog(cur realm, t *testing.T) {
	resetBoard()
	id := postAs(cur, 750000)
	claimAndSubmit(cur, id)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveQuest(cross(cur), id)

	board := Render("")
	if !strings.Contains(board, "Slay the CSS goblin") || !strings.Contains(board, "COMPLETED") {
		t.Fatalf("board render wrong: %q", board)
	}
	detail := Render("quest/1")
	for _, want := range []string{"POSTED", "CLAIMED", "SUBMITTED", "APPROVED", "750000"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("quest detail missing %q: %q", want, detail)
		}
	}
	if stats := Render("stats"); !strings.Contains(stats, "Paid to claimers") {
		t.Fatalf("stats render wrong: %q", stats)
	}
	if guide := Render("guide"); !strings.Contains(guide, "AutoRelease") {
		t.Fatalf("guide render wrong: %q", guide)
	}
	if lb := Render("adventurers"); !strings.Contains(lb, "50 reputation") {
		t.Fatalf("leaderboard wrong: %q", lb)
	}
}
