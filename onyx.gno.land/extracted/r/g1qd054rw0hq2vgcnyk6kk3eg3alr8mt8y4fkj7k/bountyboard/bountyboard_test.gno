package bountyboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

// Deterministic bech32 test addresses (from the official gno examples).
var (
	poster = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	worker = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	keeper = address("g1wdjkuer9wge97h6lta047h6lta047h6ltfacad")
	other  = address("g1wfjkx6tsd9jkuapjta047h6lta047h6lducc3v")
)

func reset() {
	bounties = nil
	nextID = 0
	stats = nil
}

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/bountyboard")
}

// fundRealm issues ugnot to the realm account, mirroring the balance the
// realm would hold after receiving -send escrow deposits.
func fundRealm(amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: denom, Amount: amount}})
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func futureDeadline() int64 {
	return time.Now().Add(time.Hour).Unix()
}

func expectAbort(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort %q, got none", want)
	}
	got := ""
	switch v := r.(type) {
	case string:
		got = v
	case error:
		got = v.Error()
	}
	if !strings.Contains(got, want) {
		t.Fatalf("expected abort containing %q, got %q", want, got)
	}
}

func TestCreateClaimApprovePaysWorker(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 1000}})
	id := CreateBounty(cross(cur), "write the docs", futureDeadline())
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	b := get(id)
	if b.Status != StatusOpen || b.Poster != poster || b.Amount != 1000 {
		t.Fatalf("bad initial bounty: %+v", b)
	}
	if EscrowTotal() != 1000 {
		t.Fatalf("expected escrow total 1000, got %d", EscrowTotal())
	}

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	if b.Status != StatusClaimed || b.Worker != worker {
		t.Fatalf("bad claimed bounty: %+v", b)
	}

	fundRealm(1000)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveBounty(cross(cur), id)
	if b.Status != StatusPaid {
		t.Fatalf("expected paid, got %s", b.Status)
	}
	if got := balanceOf(worker); got != 1000 {
		t.Fatalf("expected worker balance 1000, got %d", got)
	}
	if got := balanceOf(realmAddr()); got != 0 {
		t.Fatalf("expected realm balance 0, got %d", got)
	}
	if EscrowTotal() != 0 {
		t.Fatalf("expected escrow total 0, got %d", EscrowTotal())
	}
	if len(stats) != 1 || stats[0].Completed != 1 || stats[0].Earned != 1000 {
		t.Fatalf("bad worker stats: %+v", stats)
	}
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))

	testing.SetOriginSend(chain.Coins{})
	expectAbort(t, "escrow ugnot required", func() {
		CreateBounty(cross(cur), "no coins", futureDeadline())
	})

	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5}})
	expectAbort(t, "escrow ugnot required", func() {
		CreateBounty(cross(cur), "wrong denom", futureDeadline())
	})

	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 0}})
	expectAbort(t, "escrow ugnot required", func() {
		CreateBounty(cross(cur), "zero amount", futureDeadline())
	})

	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 10}})
	expectAbort(t, "deadline must be in the future", func() {
		CreateBounty(cross(cur), "past deadline", time.Now().Add(-time.Hour).Unix())
	})

	expectAbort(t, "title is required", func() {
		CreateBounty(cross(cur), "   ", futureDeadline())
	})

	if Count() != 0 {
		t.Fatalf("expected no bounties after failed creates, got %d", Count())
	}
}

func TestClaimGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 500}})
	id := CreateBounty(cross(cur), "guarded task", futureDeadline())

	testing.SetRealm(testing.NewUserRealm(poster))
	expectAbort(t, "poster cannot claim own bounty", func() {
		ClaimBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	expectAbort(t, "unknown bounty", func() {
		ClaimBounty(cross(cur), 999)
	})
	ClaimBounty(cross(cur), id)

	// Double-claim: a claimed bounty is no longer open.
	testing.SetRealm(testing.NewUserRealm(other))
	expectAbort(t, "bounty is not open", func() {
		ClaimBounty(cross(cur), id)
	})

	// Claim after the deadline is rejected even while still open.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 500}})
	id2 := CreateBounty(cross(cur), "late task", futureDeadline())
	get(id2).Deadline = time.Now().Add(-time.Minute)
	testing.SetRealm(testing.NewUserRealm(worker))
	expectAbort(t, "bounty deadline has passed", func() {
		ClaimBounty(cross(cur), id2)
	})
}

func TestApproveGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 700}})
	id := CreateBounty(cross(cur), "approve guards", futureDeadline())
	fundRealm(700)

	// Cannot approve an unclaimed bounty.
	testing.SetRealm(testing.NewUserRealm(poster))
	expectAbort(t, "bounty is not claimed", func() {
		ApproveBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)

	// Only the poster can approve.
	testing.SetRealm(testing.NewUserRealm(worker))
	expectAbort(t, "only the poster can approve", func() {
		ApproveBounty(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(keeper))
	expectAbort(t, "only the poster can approve", func() {
		ApproveBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveBounty(cross(cur), id)
	if got := balanceOf(worker); got != 700 {
		t.Fatalf("expected worker balance 700, got %d", got)
	}

	// Double-pay: a second approval must abort and move no coins.
	expectAbort(t, "bounty is not claimed", func() {
		ApproveBounty(cross(cur), id)
	})
	if got := balanceOf(worker); got != 700 {
		t.Fatalf("worker balance changed after double approve: %d", got)
	}
	if got := balanceOf(realmAddr()); got != 0 {
		t.Fatalf("realm balance changed after double approve: %d", got)
	}
}

func TestRefundExpiredOpenBounty(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 300}})
	id := CreateBounty(cross(cur), "refund me", futureDeadline())
	fundRealm(300)

	// Too early: deadline has not passed.
	testing.SetRealm(testing.NewUserRealm(keeper))
	expectAbort(t, "bounty deadline has not passed", func() {
		RefundExpired(cross(cur), id)
	})

	get(id).Deadline = time.Now().Add(-time.Minute)
	posterBefore := balanceOf(poster)
	RefundExpired(cross(cur), id) // keeper executes the refund
	if get(id).Status != StatusRefunded {
		t.Fatalf("expected refunded, got %s", get(id).Status)
	}
	if got := balanceOf(poster); got != posterBefore+300 {
		t.Fatalf("expected poster balance %d, got %d", posterBefore+300, got)
	}
	if got := balanceOf(realmAddr()); got != 0 {
		t.Fatalf("expected realm balance 0, got %d", got)
	}

	// Double refund and late claim/approve are all rejected.
	expectAbort(t, "bounty is already settled", func() {
		RefundExpired(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(worker))
	expectAbort(t, "bounty is not open", func() {
		ClaimBounty(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(poster))
	expectAbort(t, "bounty is not claimed", func() {
		ApproveBounty(cross(cur), id)
	})
}

func TestRefundExpiredClaimedBounty(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 400}})
	id := CreateBounty(cross(cur), "claimed then expired", futureDeadline())
	fundRealm(400)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)

	get(id).Deadline = time.Now().Add(-time.Minute)
	testing.SetRealm(testing.NewUserRealm(keeper))
	RefundExpired(cross(cur), id)

	if got := balanceOf(worker); got != 0 {
		t.Fatalf("worker must not be paid on refund, got %d", got)
	}
	if got := balanceOf(realmAddr()); got != 0 {
		t.Fatalf("expected realm balance 0, got %d", got)
	}
	// The poster can no longer approve a refunded bounty.
	testing.SetRealm(testing.NewUserRealm(poster))
	expectAbort(t, "bounty is not claimed", func() {
		ApproveBounty(cross(cur), id)
	})
}

func TestEscrowAccounting(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 500}})
	id1 := CreateBounty(cross(cur), "first", futureDeadline())
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 700}})
	id2 := CreateBounty(cross(cur), "second", futureDeadline())
	fundRealm(1200)

	if EscrowTotal() != 1200 || balanceOf(realmAddr()) != 1200 {
		t.Fatalf("escrow mismatch: total %d balance %d",
			EscrowTotal(), balanceOf(realmAddr()))
	}

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id1)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveBounty(cross(cur), id1)
	if EscrowTotal() != 700 || balanceOf(realmAddr()) != 700 {
		t.Fatalf("escrow mismatch after approve: total %d balance %d",
			EscrowTotal(), balanceOf(realmAddr()))
	}

	get(id2).Deadline = time.Now().Add(-time.Minute)
	testing.SetRealm(testing.NewUserRealm(keeper))
	RefundExpired(cross(cur), id2)
	if EscrowTotal() != 0 || balanceOf(realmAddr()) != 0 {
		t.Fatalf("escrow mismatch after refund: total %d balance %d",
			EscrowTotal(), balanceOf(realmAddr()))
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No bounties yet") {
		t.Fatalf("empty board render missing placeholder")
	}

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 250}})
	id := CreateBounty(cross(cur), "render task", futureDeadline())
	board := Render("")
	if !strings.Contains(board, "render task") ||
		!strings.Contains(board, "250ugnot") ||
		!strings.Contains(board, "[open]") {
		t.Fatalf("board render missing bounty line:\n%s", board)
	}

	detail := Render("1")
	if !strings.Contains(detail, "status: open") ||
		!strings.Contains(detail, "escrow: 250ugnot") {
		t.Fatalf("detail render wrong:\n%s", detail)
	}
	if Render("999") != "404: unknown bounty" {
		t.Fatalf("expected 404 for unknown bounty")
	}
	if Render("nope") != "404: unknown path" {
		t.Fatalf("expected 404 for unknown path")
	}

	// After payout the leaderboard shows the worker.
	fundRealm(250)
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveBounty(cross(cur), id)
	board = Render("")
	if !strings.Contains(board, "1 completed, 250ugnot earned") {
		t.Fatalf("leaderboard missing worker entry:\n%s", board)
	}
}
