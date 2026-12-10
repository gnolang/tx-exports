package kumpulpot

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// Test actors (valid bech32 g1 addresses, test-only).
var (
	creatorAddr     = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	beneficiaryAddr = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	pledgerAAddr    = address("g1wdjkuer9wge97h6lta047h6lta047h6ltfacad")
	pledgerBAddr    = address("g1wfjkx6tsd9jkuapjta047h6lta047h6lducc3v")
)

// setup resets realm state and funds the realm account so payouts
// (claim/refund/excess) have a balance to draw from in tests.
func setup(cur realm) {
	pots = nil
	pkgAddr := chain.PackageAddress("gno.land/r/g1m8s6pexseztjm9ncfdr56vrxjmfp824rl343mr/kumpulpot")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000000}})
	_ = cur
}

func balanceOf(cur realm, addr address) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoin(addr, "ugnot")
}

func attachUgnot(amount int64) {
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

// expectPanic runs fn and fails the test unless the realm call
// aborts with a message containing substr. Realm panics cross a
// realm boundary, so they are asserted with uassert rather than
// recover().
func expectPanic(t *testing.T, rlm realm, substr string, fn func()) {
	uassert.AbortsWithMessage(t, rlm, substr, fn)
}

func futureDeadline() int64 {
	return time.Now().Unix() + 3600
}

// expire moves a pot's deadline into the past (test-only time travel).
func expire(potID int) {
	pots[potID-1].deadline = time.Now().Unix() - 1
}

func TestCreatePot(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Garden tools", "Shared tools", beneficiaryAddr, 5000000, futureDeadline())
	if id != 1 {
		t.Fatalf("first pot ID = %d, want 1", id)
	}
	if PotCount() != 1 {
		t.Fatalf("PotCount = %d, want 1", PotCount())
	}
	if Status(id) != "open" {
		t.Fatalf("status = %q, want open", Status(id))
	}
	info := PotInfo(id)
	if !strings.Contains(info, "goal_ugnot=5000000") || !strings.Contains(info, "raised_ugnot=0") {
		t.Fatalf("unexpected PotInfo: %s", info)
	}
}

func TestCreatePotValidation(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	expectPanic(t, cur, "title must not be empty", func() {
		CreatePot(cross(cur), "  ", "", beneficiaryAddr, 100, futureDeadline())
	})
	expectPanic(t, cur, "beneficiary must not be empty", func() {
		CreatePot(cross(cur), "x", "", address(""), 100, futureDeadline())
	})
	expectPanic(t, cur, "goal must be positive", func() {
		CreatePot(cross(cur), "x", "", beneficiaryAddr, 0, futureDeadline())
	})
	expectPanic(t, cur, "deadline must be in the future", func() {
		CreatePot(cross(cur), "x", "", beneficiaryAddr, 100, time.Now().Unix()-10)
	})
	if PotCount() != 0 {
		t.Fatalf("invalid pots were created: %d", PotCount())
	}
}

func TestPledgeAndClaim(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Team gift", "", beneficiaryAddr, 3000000, futureDeadline())

	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(2000000)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(pledgerBAddr))
	attachUgnot(1000000)
	Pledge(cross(cur), id)

	if PledgeOf(id, pledgerAAddr) != 2000000 || PledgeOf(id, pledgerBAddr) != 1000000 {
		t.Fatalf("pledges not recorded: A=%d B=%d", PledgeOf(id, pledgerAAddr), PledgeOf(id, pledgerBAddr))
	}
	if Status(id) != "goal-met" {
		t.Fatalf("status = %q, want goal-met", Status(id))
	}

	// Too early to claim, and only the beneficiary may claim.
	testing.SetRealm(testing.NewUserRealm(beneficiaryAddr))
	expectPanic(t, cur, "too early: deadline not reached", func() { Claim(cross(cur), id) })
	expire(id)
	if Status(id) != "claimable" {
		t.Fatalf("status = %q, want claimable", Status(id))
	}
	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	expectPanic(t, cur, "only the beneficiary can claim", func() { Claim(cross(cur), id) })

	before := balanceOf(cur, beneficiaryAddr)
	testing.SetRealm(testing.NewUserRealm(beneficiaryAddr))
	Claim(cross(cur), id)
	if got := balanceOf(cur, beneficiaryAddr) - before; got != 3000000 {
		t.Fatalf("beneficiary received %d, want 3000000", got)
	}
	if Status(id) != "claimed" {
		t.Fatalf("status = %q, want claimed", Status(id))
	}
	expectPanic(t, cur, "pot is already claimed", func() { Claim(cross(cur), id) })
}

func TestPledgeCapAndExcessRefund(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Small pot", "", beneficiaryAddr, 1000000, futureDeadline())

	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(4000000) // 4x the goal: only 1 GNOT may be accepted
	before := balanceOf(cur, pledgerAAddr)
	Pledge(cross(cur), id)
	if PledgeOf(id, pledgerAAddr) != 1000000 {
		t.Fatalf("pledge = %d, want capped 1000000", PledgeOf(id, pledgerAAddr))
	}
	if got := balanceOf(cur, pledgerAAddr) - before; got != 3000000 {
		t.Fatalf("excess returned = %d, want 3000000", got)
	}
	// Goal reached: further pledges are rejected.
	testing.SetRealm(testing.NewUserRealm(pledgerBAddr))
	attachUgnot(1)
	expectPanic(t, cur, "goal already reached", func() { Pledge(cross(cur), id) })
}

func TestRefundWhenGoalMissed(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Big dream", "", beneficiaryAddr, 10000000, futureDeadline())

	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(700000)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(pledgerBAddr))
	attachUgnot(300000)
	Pledge(cross(cur), id)
	// Repeat pledge merges into one entry.
	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(100000)
	Pledge(cross(cur), id)
	if PledgeOf(id, pledgerAAddr) != 800000 {
		t.Fatalf("merged pledge = %d, want 800000", PledgeOf(id, pledgerAAddr))
	}

	// Refund too early / claim on a missed goal must fail.
	expectPanic(t, cur, "too early: deadline not reached", func() { Refund(cross(cur), id) })
	expire(id)
	if Status(id) != "refundable" {
		t.Fatalf("status = %q, want refundable", Status(id))
	}
	testing.SetRealm(testing.NewUserRealm(beneficiaryAddr))
	expectPanic(t, cur, "goal was not met: pledgers should refund", func() { Claim(cross(cur), id) })

	before := balanceOf(cur, pledgerAAddr)
	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	Refund(cross(cur), id)
	if got := balanceOf(cur, pledgerAAddr) - before; got != 800000 {
		t.Fatalf("refund = %d, want 800000", got)
	}
	expectPanic(t, cur, "already refunded", func() { Refund(cross(cur), id) })

	// A non-pledger cannot refund; the other pledger still can.
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	expectPanic(t, cur, "caller has no pledge in this pot", func() { Refund(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(pledgerBAddr))
	Refund(cross(cur), id)
	if PledgeOf(id, pledgerBAddr) != 0 {
		t.Fatalf("pledge after refund = %d, want 0", PledgeOf(id, pledgerBAddr))
	}
}

func TestPledgeEdgeCases(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Edge", "", beneficiaryAddr, 1000000, futureDeadline())

	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(0)
	expectPanic(t, cur, "pledge must send ugnot", func() { Pledge(cross(cur), id) })
	expectPanic(t, cur, "unknown pot ID", func() { Pledge(cross(cur), 99) })

	// Foreign denoms are rejected so they can never be trapped.
	testing.SetOriginSend(chain.Coins{{"uatom", 5}})
	expectPanic(t, cur, "only ugnot pledges are accepted", func() { Pledge(cross(cur), id) })

	// Pledging after the deadline is closed.
	expire(id)
	attachUgnot(100)
	expectPanic(t, cur, "pledging is closed: deadline passed", func() { Pledge(cross(cur), id) })
}

func TestCancelPot(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Cancel me", "", beneficiaryAddr, 1000000, futureDeadline())

	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	expectPanic(t, cur, "only the creator can cancel", func() { CancelPot(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	CancelPot(cross(cur), id)
	if Status(id) != "cancelled" {
		t.Fatalf("status = %q, want cancelled", Status(id))
	}

	// A pot with pledges can never be cancelled.
	id2 := CreatePot(cross(cur), "Keep me", "", beneficiaryAddr, 1000000, futureDeadline())
	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(10)
	Pledge(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	expectPanic(t, cur, "cannot cancel: pot already has pledges", func() { CancelPot(cross(cur), id2) })
}

func TestRenderPages(cur realm, t *testing.T) {
	setup(cur)
	home := Render("")
	if !strings.Contains(home, "KumpulPot") || !strings.Contains(home, "No pots yet") {
		t.Fatalf("empty home render unexpected:\n%s", home)
	}

	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	id := CreatePot(cross(cur), "Render pot", "desc", beneficiaryAddr, 2000000, futureDeadline())
	testing.SetRealm(testing.NewUserRealm(pledgerAAddr))
	attachUgnot(1000000)
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(pledgerBAddr))
	attachUgnot(500000)
	Pledge(cross(cur), id)

	home = Render("")
	if !strings.Contains(home, "Render pot") || !strings.Contains(home, "75%") {
		t.Fatalf("home render missing pot/progress:\n%s", home)
	}
	detail := Render("pot/1")
	if !strings.Contains(detail, "Pledgers") || !strings.Contains(detail, pledgerAAddr.String()) {
		t.Fatalf("detail render missing pledgers:\n%s", detail)
	}
	if got := Render("pot/42"); !strings.Contains(got, "not found") {
		t.Fatalf("missing pot render = %q", got)
	}
	board := Render("leaderboard")
	ia := strings.Index(board, pledgerAAddr.String())
	ib := strings.Index(board, pledgerBAddr.String())
	if ia < 0 || ib < 0 || ia > ib {
		t.Fatalf("leaderboard order wrong (A should rank above B):\n%s", board)
	}
	if help := Render("help"); !strings.Contains(help, "all-or-nothing") {
		t.Fatalf("help render unexpected:\n%s", help)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0"}, {1, "0.000001"}, {1000000, "1"}, {1500000, "1.5"},
		{1234567, "1.234567"}, {10000000, "10"},
	}
	for _, c := range cases {
		if got := formatGNOT(c.in); got != c.want {
			t.Fatalf("formatGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}
