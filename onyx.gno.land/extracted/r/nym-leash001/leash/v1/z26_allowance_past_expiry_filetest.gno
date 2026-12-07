// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, time.Now().Unix()-1, nil)
}

// Error:
// ErrExpired: allowance has expired
