package scoped

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// Follow across realms: an edge written to generation 1 AFTER this realm
// attached is visible here at once, and this realm's own edge never reaches
// generation 1.
func TestFollowAcrossRealms(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	v1.Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	v1.Set(cross(cur), alice, "", 60)
	uassert.Equal(t, 60, Mutual("", alice, bob), "a post-attach write of the parent is visible")

	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, 90)
	testing.SetRealm(testing.NewUserRealm(bob))
	Set(cross(cur), alice, 70)
	uassert.Equal(t, 70, Mutual(Scope, alice, bob))
	uassert.Equal(t, 0, v1.Reader().Mutual(Scope, alice, bob), "nothing reaches the parent")

	testing.SetRealm(testing.NewUserRealm(alice))
	Propose(cross(cur), bob)
	uassert.Equal(t, 1, Matches(bob))
	uassert.Equal(t, 0, len(v1.Reader().Matches(Scope, bob)))

	err := g.Set("", alice, bob, 1, 1)
	uassert.True(t, err != nil && strings.Contains(err.Error(), "writes only scopes"), "the global scope is the parent's")
}

func ExampleRender() {
	print(Render(""))
	// Output:
	// # A scoped ecosystem
	// This realm runs its own affinity graph, attached to generation 1. It sees every global edge as it is written and adds its own under `example:`. Append `:<address>` to compare both layers.
	//
	// [Declare an affinity here](/r/moul/affinity/examples/scoped/v0$help&func=Set&to=&weight=50)
}
