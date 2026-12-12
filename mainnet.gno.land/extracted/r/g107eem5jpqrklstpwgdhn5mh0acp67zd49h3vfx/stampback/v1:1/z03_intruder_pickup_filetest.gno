// PKGPATH: gno.land/r/test/intruder
package intruder

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	mallory = testutils.TestAddress("mallory")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := stampback.Post(cross(cur), bob, "for bob", 72)
	testing.SetRealm(testing.NewUserRealm(mallory))
	stampback.PickUp(cross(cur), id)
}

// Error:
// stampback: PickUp: no postcard #1 is waiting for you
