// PKGPATH: gno.land/r/test/notifyuser
package notifyuser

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
	stampback.Notify(cross(cur), bob, "pretending to be a realm", 1)
}

// Error:
// stampback: Notify: only another realm's code may call Notify; accounts use Post
