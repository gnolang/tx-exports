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
	leash.SetAllowance(cross(cur), agent, "ugnot", 1000, 3600, 0, 0, " "+shop.String()+" , "+cafe.String()+" ")
	println(leash.GetAllowance(agent, "ugnot"))
}

// Output:
// {"owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","agent":"g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24","token":"ugnot","perPeriod":"1000","periodSec":"3600","perTxCap":"0","expiresAt":"0","recipients":["g1wd5x7uzlta047h6lta047h6lta047h6lw8qs6c","g1vdskve2lta047h6lta047h6lta047h6lyppffe"],"spent":"0","remaining":"1000","windowEnd":"1234571490"}
