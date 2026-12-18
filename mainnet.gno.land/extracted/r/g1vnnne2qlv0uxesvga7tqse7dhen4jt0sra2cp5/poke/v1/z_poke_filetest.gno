// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/poke/v1/filetests/z_poke_filetest

package z_poke_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	"gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/poke/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(bob))
	poke.Poke(cross(cur), alice, "  gm, your turn  ")
	println(poke.Received(alice), poke.Total())
}

// Output:
// 1 1
