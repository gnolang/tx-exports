// PKGPATH: gno.land/r/test/z8
// A room cannot take another room's item unless it was offered.
package z8

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/foundry"
	"gno.land/r/test/uc/thief"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	foundry.Plant(cross(cur), 1, 0)
	testing.SkipHeights(31)
	thief.Plant(cross(cur), -1, 0)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("erin")))
	undercroft.Enter(cross(cur))
	undercroft.Go(cross(cur), "e")
	undercroft.Do(cross(cur), "pull", "")
	undercroft.Walk(cross(cur), "ww")
	println(undercroft.Use(cross(cur), foundry.Key()))
	undercroft.Do(cross(cur), "grab", "")
}

// Output:
// ## Test Thief
//
// The thief pockets it, since you offered.

// Error:
// undercroft: a room can only take its own items, or the one offered to it
