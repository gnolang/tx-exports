package snapshot

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// A write to generation 1 after the pin is invisible through it.
func TestPinIgnoresLaterWrites(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	v1.Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	v1.Set(cross(cur), alice, "", 60)
	uassert.Equal(t, 60, v1.Reader().Mutual("", alice, bob))
	uassert.Equal(t, 0, AtStart().Mutual("", alice, bob), "the contest opened before they met")
}

func ExampleRender() {
	print(Render(""))
	// Output:
	// # A contest, pinned at its start
	// Scores here come from snapshot `#1` of generation 1, taken when this realm was deployed. Append `:<address>` to compare an address at the start and now.
}
