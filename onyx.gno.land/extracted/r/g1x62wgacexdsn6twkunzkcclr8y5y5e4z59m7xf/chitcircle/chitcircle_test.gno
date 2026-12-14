package chitcircle

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func reset() {
	circles = make(map[int]*Circle)
	order = nil
	counter = 0
}

func asUser(cur realm, name string) address {
	a := testutils.TestAddress(name)
	testing.SetRealm(testing.NewUserRealm(a))
	return a
}

func contribute(cur realm, name string, id int, amount int64) {
	asUser(cur, name)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	Contribute(cross(cur), id)
}

// Full happy path: 3 members, 3 rounds, each receives the pot once.
func TestFullCircle(cur realm, t *testing.T) {
	reset()
	pkgAddr := chain.PackageAddress("gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})

	asUser(cur, "alice")
	id := CreateCircle(cross(cur), "Family Circle", 100, 3, 7)
	uassert.Equal(t, 1, id)

	asUser(cur, "bob")
	JoinCircle(cross(cur), id)
	asUser(cur, "carol")
	JoinCircle(cross(cur), id) // full -> auto-start

	c := mustGet(id)
	uassert.Equal(t, statusActive, c.status)
	uassert.Equal(t, 1, c.round)
	uassert.Equal(t, int64(300), c.Pot())

	// Round 1 -> alice, round 2 -> bob, round 3 -> carol.
	for round := 1; round <= 3; round++ {
		contribute(cur, "alice", id, 100)
		contribute(cur, "bob", id, 100)
		uassert.Equal(t, round, c.round)
		contribute(cur, "carol", id, 100)
	}
	uassert.Equal(t, statusDone, c.status)
	uassert.Equal(t, int64(900), c.totalPaidOut)
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	asUser(cur, "alice")
	uassert.AbortsWithMessage(t, cur, "contribution must be positive", func() {
		CreateCircle(cross(cur), "X", 0, 3, 7)
	})
	uassert.AbortsWithMessage(t, cur, "members must be between 3 and 20", func() {
		CreateCircle(cross(cur), "X", 100, 2, 7)
	})
	uassert.AbortsWithMessage(t, cur, "round days must be between 1 and 90", func() {
		CreateCircle(cross(cur), "X", 100, 3, 0)
	})
	uassert.AbortsWithMessage(t, cur, "name may only contain letters, digits, space, -, _ and .", func() {
		CreateCircle(cross(cur), "<script>", 100, 3, 7)
	})
}

func TestJoinRules(cur realm, t *testing.T) {
	reset()
	asUser(cur, "alice")
	id := CreateCircle(cross(cur), "Crew", 100, 3, 7)
	uassert.AbortsWithMessage(t, cur, "already a member", func() {
		JoinCircle(cross(cur), id)
	})
	asUser(cur, "bob")
	JoinCircle(cross(cur), id)
	// Creator cannot start with only 2 members.
	asUser(cur, "alice")
	uassert.AbortsWithMessage(t, cur, "need at least 3 members to start", func() {
		StartCircle(cross(cur), id)
	})
	// Non-creator cannot start or cancel.
	asUser(cur, "bob")
	uassert.AbortsWithMessage(t, cur, "only the creator can start the circle", func() {
		StartCircle(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "only the creator can cancel the circle", func() {
		CancelCircle(cross(cur), id)
	})
	// Creator cancels while open.
	asUser(cur, "alice")
	CancelCircle(cross(cur), id)
	uassert.Equal(t, statusCancel, mustGet(id).status)
	asUser(cur, "carol")
	uassert.AbortsWithMessage(t, cur, "circle is not open for joining", func() {
		JoinCircle(cross(cur), id)
	})
}

func TestContributeRules(cur realm, t *testing.T) {
	reset()
	pkgAddr := chain.PackageAddress("gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})
	asUser(cur, "alice")
	id := CreateCircle(cross(cur), "Crew", 100, 3, 7)
	asUser(cur, "bob")
	JoinCircle(cross(cur), id)
	asUser(cur, "carol")
	JoinCircle(cross(cur), id)

	// Wrong amount is rejected.
	asUser(cur, "alice")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	uassert.AbortsWithMessage(t, cur, "send exactly the fixed contribution in ugnot", func() {
		Contribute(cross(cur), id)
	})
	// Non-member is rejected.
	asUser(cur, "mallory")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		Contribute(cross(cur), id)
	})
	// Double contribution in one round is rejected.
	contribute(cur, "alice", id, 100)
	asUser(cur, "alice")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "already contributed this round", func() {
		Contribute(cross(cur), id)
	})
}

func TestExpireRefunds(cur realm, t *testing.T) {
	reset()
	pkgAddr := chain.PackageAddress("gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000}})
	asUser(cur, "alice")
	id := CreateCircle(cross(cur), "Crew", 100, 3, 7)
	asUser(cur, "bob")
	JoinCircle(cross(cur), id)
	asUser(cur, "carol")
	JoinCircle(cross(cur), id)

	contribute(cur, "alice", id, 100)
	contribute(cur, "bob", id, 100)
	// Carol never pays. Before the deadline expiry must fail.
	uassert.AbortsWithMessage(t, cur, "round deadline has not passed", func() {
		ExpireRound(cross(cur), id)
	})
	// Move the deadline into the past and expire: refunds go out.
	mustGet(id).deadline = time.Now().Add(-time.Hour)
	ExpireRound(cross(cur), id)
	c := mustGet(id)
	uassert.Equal(t, statusDefault, c.status)
	uassert.Equal(t, 0, c.paidCount)
	// A defaulted circle accepts no more contributions.
	asUser(cur, "carol")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "circle is not active", func() {
		Contribute(cross(cur), id)
	})
}

func TestEarlyStartAndRender(cur realm, t *testing.T) {
	reset()
	asUser(cur, "alice")
	id := CreateCircle(cross(cur), "Big Crew", 250, 10, 30)
	asUser(cur, "bob")
	JoinCircle(cross(cur), id)
	asUser(cur, "carol")
	JoinCircle(cross(cur), id)
	asUser(cur, "alice")
	StartCircle(cross(cur), id)
	c := mustGet(id)
	uassert.Equal(t, statusActive, c.status)
	uassert.Equal(t, int64(750), c.Pot())

	home := Render("")
	uassert.True(t, strings.Contains(home, "Big Crew"), "home lists the circle")
	detail := Render("1")
	uassert.True(t, strings.Contains(detail, "Round: 1 of 3"), "detail shows round")
	uassert.True(t, strings.Contains(detail, "750 ugnot"), "detail shows pot")
	uassert.True(t, strings.Contains(Render("99"), "not found"), "unknown id handled")
}
