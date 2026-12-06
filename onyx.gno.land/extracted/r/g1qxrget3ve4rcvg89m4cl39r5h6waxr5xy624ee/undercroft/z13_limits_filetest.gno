// PKGPATH: gno.land/r/test/z13
// Each address may dig MaxRoomsPerOwner rooms, with a cooldown between digs.
package z13

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	jo := testutils.TestAddress("jo")
	testing.SetRealm(testing.NewUserRealm(jo))
	for i := 1; i <= undercroft.MaxRoomsPerOwner; i++ {
		undercroft.Carve(cross(cur), i, 0, "Hall", "A hall.")
		testing.SkipHeights(undercroft.DigCooldown)
	}
	println("dug", undercroft.MaxRoomsPerOwner)
	undercroft.Carve(cross(cur), 0, 1, "One too many", "No.")
}

// Output:
// dug 4

// Error:
// undercroft: each address may dig 4 rooms
