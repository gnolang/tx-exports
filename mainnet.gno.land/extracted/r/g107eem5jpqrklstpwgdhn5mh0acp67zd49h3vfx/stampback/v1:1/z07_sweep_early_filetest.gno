// PKGPATH: gno.land/r/test/sweepearly
package sweepearly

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
	id := stampback.Post(cross(cur), bob, "patience", 1)
	testing.SkipHeights(25*720 - 1) // 5 s before expiry + 24 h
	testing.SetRealm(testing.NewUserRealm(mallory))
	stampback.Sweep(cross(cur), bob, id)
}

// Error:
// stampback: Sweep: this postcard can be swept from 2009-02-15 00:31 UTC
