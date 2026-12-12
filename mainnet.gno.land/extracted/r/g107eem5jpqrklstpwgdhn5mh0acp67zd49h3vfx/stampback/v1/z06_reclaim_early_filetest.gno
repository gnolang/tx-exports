// PKGPATH: gno.land/r/test/early
package early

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
	testing.SkipHeights(719) // 5 s short of an hour
	stampback.Reclaim(cross(cur), bob, id)
}

// Error:
// stampback: Reclaim: this postcard has not expired; it expires 2009-02-14 00:31 UTC
