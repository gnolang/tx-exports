// PKGPATH: gno.land/r/test/z12
// A room that panics aborts only the step into it; Return never runs room code.
package z12

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/broken"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	broken.Plant(cross(cur), 1, 0)
	ivy := testutils.TestAddress("ivy")
	testing.SetRealm(testing.NewUserRealm(ivy))
	undercroft.Enter(cross(cur))
	println(strings.HasPrefix(undercroft.Return(cross(cur)), "## The Trapdoor"))
	undercroft.Go(cross(cur), "e")
}

// Output:
// true

// Error:
// the ceiling caves in
