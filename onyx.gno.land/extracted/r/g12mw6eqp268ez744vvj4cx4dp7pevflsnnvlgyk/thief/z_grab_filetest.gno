// PKGPATH: gno.land/r/test/victim
package victim

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
	"gno.land/r/g12mw6eqp268ez744vvj4cx4dp7pevflsnnvlgyk/thief"
)

// Even the addressee cannot pick a postcard up through the relay.
func main(cur realm) {
	alice, bob := testutils.TestAddress("alice"), testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := stampback.Post(cross(cur), bob, "for bob", 72)
	testing.SetRealm(testing.NewUserRealm(bob))
	thief.Grab(cross(cur), id)
}

// Error:
// stampback: PickUp: must be called directly by an account, not through a realm or a script
