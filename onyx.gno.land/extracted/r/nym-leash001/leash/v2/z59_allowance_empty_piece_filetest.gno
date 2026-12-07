// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v2"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	cafe := testutils.TestAddress("cafe")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, shop.String()+",,"+cafe.String())
}

// Error:
// ErrInvalidAddress: not a valid address
