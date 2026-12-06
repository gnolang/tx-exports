// PKGPATH: gno.land/r/test/z14
// Every gnoweb page renders, and room pages offer actions.
package z14

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/test/uc/foundry"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

func main(cur realm) {
	foundry.Plant(cross(cur), 1, 0)
	kim := testutils.TestAddress("kim")
	testing.SetRealm(testing.NewUserRealm(kim))
	undercroft.Enter(cross(cur))
	undercroft.Go(cross(cur), "e")
	undercroft.Do(cross(cur), "pull", "")
	undercroft.SetHandle(cross(cur), "Kim of the Kegs")

	home := undercroft.Render("")
	println(strings.Contains(home, "data:image/svg+xml;base64,"), strings.Contains(home, "Test Foundry"))
	room := undercroft.Render("room/1")
	println(strings.Contains(room, "$help&func=Go&dir=w"), strings.Contains(room, "func=Do&arg=&verb=pull") || strings.Contains(room, "func=Do&verb=pull"))
	println(strings.Contains(room, "<gno-form exec=\"Do\">"), strings.Contains(room, "Brass Key"))
	p := undercroft.Render("player/" + kim.String())
	println(strings.Contains(p, "# Kim of the Kegs"), strings.Contains(p, "Brass Key × 1"))
	println(strings.Contains(undercroft.Render("ledger"), "Kim of the Kegs"))
	println(strings.Contains(undercroft.Render("items"), "Lantern"))
	println(strings.Contains(undercroft.Render("dig"), "<gno-form exec=\"Carve\">"))
	println(strings.Contains(undercroft.Render("room/99"), "No such room"))
	println(strings.HasPrefix(undercroft.WorldJSON(), "{\"rooms\":2,\"players\":1"))
	println(strings.Contains(undercroft.RecentJSON(), "found **Test Foundry**"))
	println(undercroft.Preview(1) == "Bellows wheeze. A lever juts from the wall.")
}

// Output:
// true true
// true true
// true true
// true true
// true
// true
// true
// true
// true
// true
// true
