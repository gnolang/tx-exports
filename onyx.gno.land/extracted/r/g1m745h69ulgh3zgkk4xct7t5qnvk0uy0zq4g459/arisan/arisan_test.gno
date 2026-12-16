package arisan

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1m745h69ulgh3zgkk4xct7t5qnvk0uy0zq4g459/arisan"

func reset() { circles = nil }

func balance(cur realm, addr address) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoin(addr, "ugnot")
}

// contributeAs simulates a member sending exactly amount ugnot: the coins
// are issued to the realm (as a real -send would land them) and
// OriginSend is set to match.
func contributeAs(cur realm, addr address, id int, amount int64) {
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{"ugnot", amount}})
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
	Contribute(cross(cur), id)
}

func TestFullLifecycle(cur realm, t *testing.T) {
	defer reset()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	citra := testutils.TestAddress("citra")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Tavern Regulars", 1000, 3, 7)
	uassert.Equal(t, 1, id)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(citra))
	JoinCircle(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	StartCircle(cross(cur), id)

	members := []address{alice, bob, citra}
	for round := 0; round < 3; round++ {
		for _, m := range members {
			contributeAs(cur, m, id, 1000)
		}
		// pot of 3000 went to this round's recipient, in join order
		uassert.Equal(t, int64(3000), balance(cur, members[round]))
	}
	c := circles[0]
	uassert.Equal(t, "completed", c.status.String())
	uassert.Equal(t, int64(9000), c.totalPaidOut)
	uassert.True(t, strings.Contains(Render("1"), "completed"))
	uassert.True(t, strings.Contains(Render(""), "Tavern Regulars"))
}

func TestGuards(cur realm, t *testing.T) {
	defer reset()
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")
	citra := testutils.TestAddress("citra2")
	dodi := testutils.TestAddress("dodi2")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "size must be 3-12", func() {
		CreateCircle(cross(cur), "Too Small", 1000, 2, 7)
	})
	uassert.AbortsWithMessage(t, cur, "name must be 3-40 chars: letters, digits, space, - or _", func() {
		CreateCircle(cross(cur), "bad [name](x)", 1000, 3, 7)
	})
	id := CreateCircle(cross(cur), "Guard Circle", 1000, 3, 7)

	// start before full, duplicate join, unknown circle
	uassert.AbortsWithMessage(t, cur, "circle is not full yet", func() { StartCircle(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "already a member", func() { JoinCircle(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "unknown circle ID", func() { JoinCircle(cross(cur), 99) })

	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(citra))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(dodi))
	uassert.AbortsWithMessage(t, cur, "circle is full", func() { JoinCircle(cross(cur), id) })

	// only creator starts
	uassert.AbortsWithMessage(t, cur, "only the creator can start", func() { StartCircle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	StartCircle(cross(cur), id)

	// wrong amount, non-member, double contribution
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 999}})
	uassert.AbortsWithMessage(t, cur, "send exactly the contribution in ugnot", func() {
		Contribute(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(dodi))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "not a member", func() { Contribute(cross(cur), id) })

	contributeAs(cur, alice, id, 1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "already contributed this round", func() {
		Contribute(cross(cur), id)
	})
}

func TestLeaveAndCancelOpen(cur realm, t *testing.T) {
	defer reset()
	alice := testutils.TestAddress("alice3")
	bob := testutils.TestAddress("bob3")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Leave Circle", 500, 3, 7)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	LeaveCircle(cross(cur), id)
	uassert.Equal(t, 1, len(circles[0].members))
	// bob can rejoin after leaving
	JoinCircle(cross(cur), id)
	uassert.Equal(t, 2, len(circles[0].members))

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "creator cannot leave; cancel instead", func() {
		LeaveCircle(cross(cur), id)
	})
	CancelCircle(cross(cur), id)
	uassert.Equal(t, "cancelled", circles[0].status.String())
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "circle is not open", func() { JoinCircle(cross(cur), id) })
}

func TestStalledRoundRefunds(cur realm, t *testing.T) {
	defer reset()
	alice := testutils.TestAddress("alice4")
	bob := testutils.TestAddress("bob4")
	citra := testutils.TestAddress("citra4")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Stalled Circle", 1000, 3, 7)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(citra))
	JoinCircle(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	StartCircle(cross(cur), id)

	// two of three pay, then the deadline passes (citra defaulted)
	contributeAs(cur, alice, id, 1000)
	contributeAs(cur, bob, id, 1000)
	uassert.AbortsWithMessage(t, cur, "round deadline has not passed", func() {
		CancelStalled(cross(cur), id)
	})
	circles[0].deadline = time.Now().Add(-time.Hour)

	// late contribution is refused; anyone can trigger the refund
	testing.SetRealm(testing.NewUserRealm(citra))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsWithMessage(t, cur, "round deadline passed; cancel the stalled circle", func() {
		Contribute(cross(cur), id)
	})
	CancelStalled(cross(cur), id)
	uassert.Equal(t, "cancelled", circles[0].status.String())
	uassert.Equal(t, int64(1000), balance(cur, alice))
	uassert.Equal(t, int64(1000), balance(cur, bob))
	uassert.Equal(t, int64(0), balance(cur, citra))
}

func TestRenderUnknown(cur realm, t *testing.T) {
	defer reset()
	uassert.Equal(t, "404: unknown circle", Render("7"))
	uassert.Equal(t, "404: unknown circle", Render("x"))
	uassert.True(t, strings.Contains(Render(""), "No circles yet"))
}
