// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	rk "gno.land/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper"
)

func main(cur realm) {
	host := testutils.TestAddress("host4")
	stranger := testutils.TestAddress("stranger4")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(nil)
	id := rk.OpenRound(cross(cur), "Host only tab", 10000000, 72)

	// non-host claim must panic
	testing.SetRealm(testing.NewUserRealm(stranger))
	rk.Claim(cross(cur), id)
}

// Error:
// only the host can claim
