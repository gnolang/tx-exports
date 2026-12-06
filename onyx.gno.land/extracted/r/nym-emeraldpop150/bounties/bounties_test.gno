package bounties

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice") // poster
	bob   = testutils.TestAddress("bob")   // hunter
	carol = testutils.TestAddress("carol") // hunter

	reward = chain.Coins{chain.NewCoin("ugnot", 1000000)}
)

// paid records the last payout instead of moving real coins.
var (
	paidTo    address
	paidCoins chain.Coins
)

func setup(t *testing.T) {
	t.Helper()
	bounties = nil
	paidTo = ""
	paidCoins = nil
	payFn = func(to address, coins chain.Coins) {
		paidTo = to
		paidCoins = coins
	}
}

func post(cur realm, t *testing.T) int {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(reward)
	id := CreateBounty(cross(cur), "Build a logo", "SVG, gnome themed")
	testing.SetOriginSend(nil)
	return id
}

func mustPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic %q, got none", want)
	}
	if msg, ok := r.(string); ok && !strings.Contains(msg, want) {
		t.Fatalf("expected panic %q, got %q", want, msg)
	}
}

func TestCreateBounty(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	if id != 0 {
		t.Fatalf("expected id 0, got %d", id)
	}
	b := bounties[0]
	if b.Poster != alice || b.Title != "Build a logo" || b.Reward.String() != reward.String() {
		t.Fatalf("bounty saved wrong: %+v", b)
	}
}

func TestCreateNeedsTitleAndReward(cur realm, t *testing.T) {
	setup(t)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(reward)
	mustPanic(t, "title is required", func() { CreateBounty(cross(cur), "  ", "x") })
	testing.SetOriginSend(nil)
	mustPanic(t, "send GNOT", func() { CreateBounty(cross(cur), "Logo", "x") })
}

func TestSubmit(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://github.com/bob/logo")
	if len(bounties[id].Subs) != 1 || bounties[id].Subs[0].Hunter != bob {
		t.Fatalf("submission not saved")
	}
}

func TestPosterCannotSubmit(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "own bounty", func() { Submit(cross(cur), id, "https://x") })
}

func TestPickWinnerPaysHunter(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://bob")
	testing.SetRealm(testing.NewUserRealm(carol))
	Submit(cross(cur), id, "https://carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	PickWinner(cross(cur), id, 1)

	if bounties[id].Winner != carol || !bounties[id].Closed {
		t.Fatalf("winner not recorded")
	}
	if paidTo != carol || paidCoins.String() != reward.String() {
		t.Fatalf("expected %s paid to carol, got %s to %s", reward, paidCoins, paidTo)
	}
}

func TestOnlyPosterPicks(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://bob")
	mustPanic(t, "only the poster", func() { PickWinner(cross(cur), id, 0) })
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	setup(t)
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur), id)
	if paidTo != alice || !bounties[id].Closed {
		t.Fatalf("refund failed")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "closed", func() { Submit(cross(cur), id, "https://late") })
}

func TestRender(cur realm, t *testing.T) {
	setup(t)
	if !strings.Contains(Render(""), "No bounties yet") {
		t.Fatalf("empty board wrong")
	}
	id := post(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "https://bob")
	if !strings.Contains(Render(""), "Build a logo") {
		t.Fatalf("list missing bounty")
	}
	if !strings.Contains(Render("0"), "https://bob") {
		t.Fatalf("detail missing submission")
	}
	if Render("99") != "# Not found" {
		t.Fatalf("missing bounty should be not found")
	}
}
