// PKGPATH: gno.land/r/test/buyer
package buyer

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/shop"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

// A buyer orders from the shop; the shop leaves the buyer a postcard that
// names the shop as its sender. The buyer picks it up.
func main(cur realm) {
	buyer := testutils.TestAddress("buyer")
	testing.SetRealm(testing.NewUserRealm(buyer))
	id := shop.Order(cross(cur), "a mug")
	c, _ := stampback.Get(buyer, id)
	println(c.From)
	println(c.ByRealm)
	println(c.Text)
	stampback.PickUp(cross(cur), id)
	println(stampback.Waiting(buyer))
}

// Output:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/shop
// true
// Order 1 received: a mug. It ships within 3 days.
// 0
