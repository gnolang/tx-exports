// PKGPATH: gno.land/r/test/z6
// A gate written by one author checks an item minted by another.
package z6

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/door"
	"gno.land/r/test/uc/foundry"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	foundry.Plant(cross(cur), 1, 0) // #1 east of the Trapdoor
	testing.SkipHeights(31)
	door.Plant(cross(cur), 0, 1) // #2 south of the Trapdoor
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	undercroft.Enter(cross(cur))
	println(undercroft.Go(cross(cur), "s"))
	println(strings.Contains(undercroft.PlayerJSON(testutils.TestAddress("carol").String()), "\"at\":0"))
	undercroft.Walk(cross(cur), "e")
	undercroft.Do(cross(cur), "pull", "")
	s := undercroft.Walk(cross(cur), "ws")
	println(s)
}

// Output:
// **Test Door** will not let you in. It is locked\.
//
// > A voice behind the door: no key, no entry\.
// true
// _Passed through The Trapdoor._
//
// ## Test Door
//
// A round door, now open.
//
// _Exits: north_
