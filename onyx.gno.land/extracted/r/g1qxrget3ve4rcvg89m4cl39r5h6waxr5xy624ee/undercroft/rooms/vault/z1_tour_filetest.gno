// PKGPATH: gno.land/r/test/tour
// The full seed tour: lantern, key, token, vault. Seven rooms, six realms,
// two authors.
package tour

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	_ "gno.land/r/g14vqqfw7m9u2ajd9utec37hyx9gsj87cchxn6u2/grotto"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
	_ "gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/scribe"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/vault"
)

func has(s, sub string) bool { return strings.Contains(s, sub) }

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ana")))
	undercroft.Enter(cross(cur))

	// Foundry: three breaths on three blocks
	println(has(undercroft.Go(cross(cur), "e"), "THREE BREATHS"))
	println(has(undercroft.Do(cross(cur), "pull", ""), "(1/3)"))
	println(has(undercroft.Do(cross(cur), "pull", ""), "next block"))
	testing.SkipHeights(1)
	undercroft.Do(cross(cur), "pull", "")
	testing.SkipHeights(1)
	println(has(undercroft.Do(cross(cur), "pull", ""), "brass key drops"))

	// Door lets the key through; the vault does not (no token yet)
	println(has(undercroft.Go(cross(cur), "e"), "Forty gears"))
	println(has(undercroft.Go(cross(cur), "e"), "Still missing: a well token"))

	// Echo, then the well hears it
	undercroft.Return(cross(cur))
	undercroft.Go(cross(cur), "n")
	undercroft.Do(cross(cur), "shout", "is anyone *there*?")
	w := undercroft.Go(cross(cur), "n")
	println(has(w, `is anyone \*there\*?`))
	println(has(undercroft.Do(cross(cur), "answer", "a tunnel"), "No,"))
	println(has(undercroft.Do(cross(cur), "answer", "A Hole."), "stone token"))

	// Walk all the way to the vault and carve a name
	v := undercroft.Walk(cross(cur), "ss3e")
	println(has(v, "Passed through"), has(v, "You carve your name"), vault.Carved())
	undercroft.Walk(cross(cur), "w")
	undercroft.Walk(cross(cur), "e")
	println(vault.Carved())

	// The vault's web page previews it as a ghost: no carving
	undercroft.Render("room/" + strconv.Itoa(vault.ID))
	println(vault.Carved())

	// Grotto by the second author; scribe
	undercroft.Return(cross(cur))
	println(has(undercroft.Go(cross(cur), "s"), "glowcaps"))
	println(has(undercroft.Do(cross(cur), "pick", ""), "You carry 1"))
	println(has(undercroft.Do(cross(cur), "eat", ""), "walls breathe"))
	undercroft.Walk(cross(cur), "nw")
	undercroft.Do(cross(cur), "write", "ana was here <b>")
	println(has(undercroft.Do(cross(cur), "look", ""), `ana was here \<b\>`))
}

// Output:
// true
// true
// true
// true
// true
// true
// true
// true
// true
// true true 1
// 1
// 1
// true
// true
// true
// true
