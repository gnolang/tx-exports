// PKGPATH: gno.land/r/test/z1
// Entering gives a lantern once; walking into rock is refused; Return is safe.
package z1

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	s := undercroft.Enter(cross(cur))
	println(strings.Contains(s, "## The Trapdoor"), strings.Contains(s, "hands you a lantern"))
	s = undercroft.Enter(cross(cur))
	println(strings.Contains(s, "hands you a lantern")) // only once
	println(undercroft.Go(cross(cur), "n"))
	println(strings.Contains(undercroft.PlayerJSON(alice.String()), "\"name\":\"Lantern\",\"glyph\":\"🏮\",\"room\":0"))
	println(strings.HasPrefix(undercroft.Return(cross(cur)), "## The Trapdoor"))
	println(undercroft.PlayerJSON("g1nobody"))
}

// Output:
// true true
// false
// Solid rock to the north. Nobody has dug there yet — you could.
// true
// true
// null
