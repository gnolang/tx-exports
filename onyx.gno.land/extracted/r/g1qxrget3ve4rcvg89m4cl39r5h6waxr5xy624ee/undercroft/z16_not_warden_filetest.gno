// PKGPATH: gno.land/r/test/z16
// Only the warden can seal a room.
package z16

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("hal")))
	undercroft.Seal(cross(cur), 0, "nope")
}

// Error:
// undercroft: warden only
