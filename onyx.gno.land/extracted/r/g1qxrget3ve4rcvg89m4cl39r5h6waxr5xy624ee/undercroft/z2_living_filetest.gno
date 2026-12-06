// PKGPATH: gno.land/r/test/z2
// A realm digs a living room; visitors walk in, act, and get minted items.
package z2

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/foundry"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	println(foundry.Plant(cross(cur), 1, 0))
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	undercroft.Enter(cross(cur))
	s := undercroft.Go(cross(cur), "east")
	println(strings.HasPrefix(s, "## Test Foundry"), strings.Contains(s, "_Exits: west_"))
	println(undercroft.Do(cross(cur), "PULL", ""))
	println(undercroft.Do(cross(cur), "pull", ""))
	println(undercroft.Do(cross(cur), "dance", ""))
	j := undercroft.RoomJSON(1)
	println(strings.Contains(j, "\"verbs\":[\"pull\"]"), strings.Contains(j, "\"acts\":true"), strings.Contains(j, "\"minted\":2"))
	println(strings.Contains(undercroft.MapJSON(), "\"path\":\"gno.land/r/test/uc/foundry\""))
}

// Output:
// 1
// true true
// ## Test Foundry
//
// Clank. You hold 1 key(s).
// ## Test Foundry
//
// Clank. You hold 2 key(s).
// ## Test Foundry
//
// The lever is the only thing here.
// true true true
// true
