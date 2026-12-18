// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/poke/v1/filetests/z_poke_cooldown_filetest

package z_poke_cooldown_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	"gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/poke/v1"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	poke.Poke(cross(cur), testutils.TestAddress("alice"), "hi")
	poke.Poke(cross(cur), testutils.TestAddress("alice"), "hi again")
}

// Error:
// poke: you just poked them, try again in a minute
