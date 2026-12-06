// PKGPATH: gno.land/r/test/z7
// A room that hoards a Visit cannot use it after the call returns.
package z7

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/thief"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	thief.Plant(cross(cur), -1, 0)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("dave")))
	undercroft.Enter(cross(cur))
	undercroft.Go(cross(cur), "w")
	thief.Replay(cross(cur))
}

// Error:
// undercroft: this visit has ended
