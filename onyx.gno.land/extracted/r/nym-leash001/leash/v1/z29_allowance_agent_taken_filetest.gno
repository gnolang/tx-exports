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
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
}

// Error:
// ErrAgentTaken: agent address belongs to another owner
