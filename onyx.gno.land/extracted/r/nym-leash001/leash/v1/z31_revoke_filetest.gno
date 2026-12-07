// PKGPATH: gno.land/r/nym-leash001/test

package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	leash "gno.land/r/nym-leash001/leash/v1"
	"gno.land/r/nym-leash001/lshusd"
)

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	agent := testutils.TestAddress("agent")
	testing.SetRealm(testing.NewUserRealm(alice))
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, nil)
	leash.SetAllowance(cross(cur), agent, lshusd.Key, 2000, 3600, 0, 0, nil)
	leash.Revoke(cross(cur), agent, "ugnot")
	println(leash.GetAllowance(agent, lshusd.Key))
	leash.GetAllowance(agent, "ugnot")
}

// Output:
// {"owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"gno.land/r/nym-leash001/lshusd.lshUSD","perPeriod":"2000","periodSec":"3600","perTxCap":"0","expiresAt":"0","recipients":[],"spent":"0","remaining":"2000","windowEnd":"1234571490"}

// Error:
// ErrNoAllowance: no allowance for this agent and token
