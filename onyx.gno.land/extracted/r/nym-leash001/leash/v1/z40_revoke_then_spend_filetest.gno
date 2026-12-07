// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	shop := testutils.TestAddress("shop")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 500, 3600, 0, 0, nil)
	leash.Revoke(cross(cur), agent, "ugnot")
	testing.SetRealm(testing.NewUserRealm(agent))
	leash.Spend(cross(cur), "ugnot", shop, 100, "", 0)
}

// Error:
// ErrNoAllowance: no allowance for this agent and token
