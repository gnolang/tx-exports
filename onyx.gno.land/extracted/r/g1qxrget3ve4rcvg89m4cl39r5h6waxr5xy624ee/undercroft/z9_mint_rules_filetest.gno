// PKGPATH: gno.land/r/test/z9
// A room can only mint items it defined.
package z9

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/thief"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	thief.Plant(cross(cur), 0, -1)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("frank")))
	undercroft.Enter(cross(cur))
	undercroft.Go(cross(cur), "n")
	undercroft.Do(cross(cur), "mint", "")
}

// Error:
// undercroft: Test Thief has no item "nothing-defined"
