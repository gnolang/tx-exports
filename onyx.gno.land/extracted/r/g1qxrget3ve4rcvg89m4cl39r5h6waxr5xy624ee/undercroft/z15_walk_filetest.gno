// PKGPATH: gno.land/r/test/z15
// Walking reports every room passed and stops at solid rock.
package z15

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	lou := testutils.TestAddress("lou")
	testing.SetRealm(testing.NewUserRealm(lou))
	undercroft.Carve(cross(cur), 1, 0, "Hall A", "A.")
	testing.SkipHeights(undercroft.DigCooldown)
	undercroft.Carve(cross(cur), 2, 0, "Hall B", "B.")
	undercroft.Enter(cross(cur))
	println(undercroft.Walk(cross(cur), "3e"))
	println(strings.Contains(undercroft.PlayerJSON(lou.String()), "\"at\":2,\"steps\":2"))
	undercroft.Walk(cross(cur), "13w")
}

// Output:
// _Passed through Hall A._
//
// You stop in **Hall B**. Solid rock to the east. Nobody has dug there yet — you could.
// true

// Error:
// undercroft: route is longer than 12 steps
