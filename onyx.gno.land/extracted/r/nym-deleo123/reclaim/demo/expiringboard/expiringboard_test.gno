package expiringboard

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestExpiryGraceSweep(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	sweeper := testutils.TestAddress("sweeper")

	testing.SetRealm(testing.NewUserRealm(alice))
	AddPost(cross(cur), "temporary")

	testing.SetRealm(testing.NewUserRealm(sweeper))
	uassert.Equal(t, 0, Sweep(cross(cur), 10)) // not expired

	testing.SkipHeights(24*720 + 1) // 24h at 5s/block: expired, owner-only grace
	uassert.Equal(t, 0, Sweep(cross(cur), 10))

	testing.SkipHeights(24*720 + 1) // past grace: disclosed cleanup reward
	uassert.Equal(t, 1, Sweep(cross(cur), 10))
	n, _ := Mine(alice)
	uassert.Equal(t, 0, n)
}

func TestOwnerCanReleaseDuringGrace(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	AddPost(cross(cur), "mine")
	testing.SkipHeights(24*720 + 1)
	n, _ := Reclaim(cross(cur), 10)
	uassert.Equal(t, 1, n)
}
