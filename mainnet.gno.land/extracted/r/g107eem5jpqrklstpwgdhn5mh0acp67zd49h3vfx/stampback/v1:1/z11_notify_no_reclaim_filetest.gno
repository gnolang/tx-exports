// PKGPATH: gno.land/r/test/shop
// SEND: 1000000ugnot
package shop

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

// The buyer signs a call to the shop and pays it 1 GNOT. The shop's code
// leaves the buyer a postcard; the buyer, as signer, pays its deposit.
func main(cur realm) {
	id := stampback.Notify(cross(cur), bob, "Your order shipped.", 1)
	c, _ := stampback.Get(bob, id)
	println(c.From, c.ByRealm)
	testing.SkipHeights(720)
	testing.SetRealm(testing.NewUserRealm(alice))
	stampback.Reclaim(cross(cur), bob, id)
}

// Output:
// gno.land/r/test/shop true

// Error:
// stampback: Reclaim: postcards left by a realm cannot be reclaimed; anyone may sweep this one from 2009-02-15 00:31 UTC
