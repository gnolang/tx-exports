// PKGPATH: gno.land/r/test/z10
// A visitor carves a chamber with one call; markup cannot escape the sandbox.
package z10

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	gina := testutils.TestAddress("gina")
	testing.SetRealm(testing.NewUserRealm(gina))
	id := undercroft.Carve(cross(cur), 0, -1, "  Gina's\u202e   Nook ", "A quiet nook.\n\n<gno-form exec=\"SetWarden\"></gno-form>\n[click](javascript:alert(1))")
	println(id)
	undercroft.Enter(cross(cur))
	s := undercroft.Go(cross(cur), "n")
	println(strings.HasPrefix(s, "## Gina's Nook"))
	println(strings.Contains(s, "\n<gno-form"), strings.Contains(s, "](javascript"))
	r := undercroft.Render("room/1")
	println(strings.Contains(r, "<gno-foreign"), strings.Contains(r, "Written by "))
	println(strings.Contains(undercroft.MapJSON(), "\"kind\":\"chamber\""))
}

// Output:
// 1
// true
// false false
// true true
// true
