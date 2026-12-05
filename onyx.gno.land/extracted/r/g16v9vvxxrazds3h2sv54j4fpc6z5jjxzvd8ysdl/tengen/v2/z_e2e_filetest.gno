// PKGPATH: gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2/filetests/z_e2e_filetest
package z_e2e_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2"
)

func main(cur realm) {
	alice := testutils.TestAddress("p1")
	bob := testutils.TestAddress("p2")

	testing.SetRealm(testing.NewUserRealm(alice))
	gid := tengen.CreateChallenge(cross(cur), 9, 75, "black", "", 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	tengen.AcceptChallenge(cross(cur), gid)

	testing.SetRealm(testing.NewUserRealm(alice))
	tengen.PlayMove(cross(cur), gid, "E5")

	testing.SetRealm(testing.NewUserRealm(bob))
	tengen.PlayMove(cross(cur), gid, "C3")
	tengen.Resign(cross(cur), gid)

	gv := tengen.GetGame(gid)
	println(gv.Status, gv.Result, gv.MoveCount)
}

// Output:
// Finished B+R 2
