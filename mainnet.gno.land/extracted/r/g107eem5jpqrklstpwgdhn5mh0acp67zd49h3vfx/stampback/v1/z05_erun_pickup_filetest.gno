// PKGPATH: gno.land/r/test/erun
package erun

import (
	"chain/runtime"
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	mallory = testutils.TestAddress("mallory")
)

// `gnokey maketx run` executes a script in an ephemeral /e/ realm; only
// direct calls are accepted, so even the addressee's own script is refused.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := stampback.Post(cross(cur), bob, "for bob", 72)
	testing.SetRealm(runtime.NewRealm(bob, "gno.land/e/"+string(bob)+"/run"))
	stampback.PickUp(cross(cur), id)
}

// Error:
// stampback: PickUp: must be called directly by an account, not through a realm or a script
