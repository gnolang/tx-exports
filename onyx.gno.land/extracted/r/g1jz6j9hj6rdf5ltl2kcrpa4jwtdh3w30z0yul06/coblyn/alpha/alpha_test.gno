package alpha

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	deployer = address("g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06")
	next     = testutils.TestAddress("nextadmin")
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
	carol    = testutils.TestAddress("carol")
)


// One test walks the whole life of the roll, since the realm state is
// shared between tests: grants, a correction, a revoke, the admin
// hand-over, then Seal and every write refused after it.
func TestRoll(cur realm, t *testing.T) {
	uassert.Equal(t, 0, Count())
	uassert.True(t, strings.Contains(Render(""), "No badges yet"))
	uassert.True(t, strings.Contains(Render(alice.String()), "No Alpha Pioneer badge"))
	uassert.Equal(t, "", Badge(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { Grant(cross(cur), alice, 1, "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { Seal(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "the roll is empty", func() { Seal(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "joinBlock: the Onyx block of the Join", func() { Grant(cross(cur), alice, 0, "") })
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "result: letters only", func() { Grant(cross(cur), alice, 5, "Gold!") })
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "result: at most 16 bytes", func() { Grant(cross(cur), alice, 5, "Aaaaaaaaaaaaaaaaa") })
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "invalid address", func() { Grant(cross(cur), address("nope"), 5, "") })

	testing.SetRealm(testing.NewUserRealm(deployer))
	Grant(cross(cur), alice, 1598640, "")
	testing.SetRealm(testing.NewUserRealm(deployer))
	Grant(cross(cur), bob, 1600935, "Copper")
	testing.SetRealm(testing.NewUserRealm(deployer))
	Grant(cross(cur), carol, 1601125, "")
	uassert.Equal(t, 3, Count())
	uassert.True(t, Has(bob))
	uassert.Equal(t, `{"no":2,"address":"`+bob.String()+`","onyxJoinBlock":1600935,"alphaResult":"Copper","sealed":false}`, Badge(bob))

	// A correction keeps the number.
	testing.SetRealm(testing.NewUserRealm(deployer))
	Grant(cross(cur), alice, 1598640, "Bronze")
	uassert.Equal(t, 3, Count())
	uassert.Equal(t, `{"no":1,"address":"`+alice.String()+`","onyxJoinBlock":1598640,"alphaResult":"Bronze","sealed":false}`, Badge(alice))

	// A revoke keeps the other numbers.
	testing.SetRealm(testing.NewUserRealm(deployer))
	Revoke(cross(cur), carol)
	uassert.False(t, Has(carol))
	uassert.Equal(t, 2, Count())
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "not on the roll", func() { Revoke(cross(cur), carol) })

	home := Render("")
	uassert.True(t, strings.Contains(home, "The roll is **open**"))
	uassert.True(t, strings.Contains(home, "| 2 | "))
	uassert.True(t, strings.Contains(home, "| Bronze | 1598640 |"))
	uassert.True(t, strings.Contains(Render(bob.String()), "# Alpha Pioneer #2"))
	uassert.True(t, strings.Contains(Render("nope"), "Not an address"))

	// Admin hand-over in two steps.
	testing.SetRealm(testing.NewUserRealm(deployer))
	ProposeAdmin(cross(cur), next)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "not the proposed admin", func() { AcceptAdmin(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(next))
	AcceptAdmin(cross(cur))
	uassert.Equal(t, next, Admin())
	testing.SetRealm(testing.NewUserRealm(deployer))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { Grant(cross(cur), carol, 1, "") })

	testing.SetRealm(testing.NewUserRealm(next))
	Grant(cross(cur), carol, 1601125, "")
	uassert.Equal(t, `{"no":3,"address":"`+carol.String()+`","onyxJoinBlock":1601125,"alphaResult":"","sealed":false}`, Badge(carol))
	testing.SetRealm(testing.NewUserRealm(next))
	Seal(cross(cur))
	uassert.True(t, Sealed())

	// Sealed: no writes, even by the admin.
	testing.SetRealm(testing.NewUserRealm(next))
	uassert.AbortsWithMessage(t, cur, "the roll is sealed", func() { Grant(cross(cur), carol, 9, "Gold") })
	testing.SetRealm(testing.NewUserRealm(next))
	uassert.AbortsWithMessage(t, cur, "the roll is sealed", func() { Grant(cross(cur), testutils.TestAddress("dave"), 9, "") })
	testing.SetRealm(testing.NewUserRealm(next))
	uassert.AbortsWithMessage(t, cur, "the roll is sealed", func() { Revoke(cross(cur), alice) })
	testing.SetRealm(testing.NewUserRealm(next))
	uassert.AbortsWithMessage(t, cur, "the roll is sealed", func() { Seal(cross(cur)) })
	uassert.Equal(t, 3, Count())
	uassert.True(t, strings.HasSuffix(Badge(alice), `"sealed":true}`))
	uassert.True(t, strings.Contains(Render(""), "The roll is **sealed**"))
	uassert.True(t, strings.Contains(Render(alice.String()), "this badge is final"))
}
