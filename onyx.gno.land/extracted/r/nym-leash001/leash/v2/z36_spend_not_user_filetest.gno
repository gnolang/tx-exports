// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	shop := testutils.TestAddress("shop")
	leash.Spend(cross(cur), "ugnot", shop, 100, "", 0)
}

// Error:
// ErrNotUser: must be called directly by a user account
