// PKGPATH: gno.land/r/test/wrapper
package wrapper

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	mallory = testutils.TestAddress("mallory")
)

// A postcard addressed to a realm's address can never be picked up: the
// realm is not an account, and the chain would refund whoever signed the
// transaction that called the realm. The sender takes it back after expiry.
func main(cur realm) {
	me := chain.PackageAddress("gno.land/r/test/wrapper")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := stampback.Post(cross(cur), me, "to a realm", 1)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/wrapper"))
	stampback.PickUp(cross(cur), id)
}

// Error:
// stampback: PickUp: must be called directly by an account, not through a realm or a script
