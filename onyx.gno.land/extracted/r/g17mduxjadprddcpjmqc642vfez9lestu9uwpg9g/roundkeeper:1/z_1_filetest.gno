// PKGPATH: gno.land/r/demo/main

package main

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	rk "gno.land/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper"
)

func main(cur realm) {
	pkgAddr := chain.PackageAddress("gno.land/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000000}})

	host := testutils.TestAddress("host2")
	bob := testutils.TestAddress("bob2")

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(nil)
	id := rk.OpenRound(cross(cur), "Canceled tab", 10000000, 72)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 4000000}})
	rk.ChipIn(cross(cur), id)
	println("chipped", rk.Status(id))

	testing.SetRealm(testing.NewUserRealm(host))
	testing.SetOriginSend(nil)
	rk.Cancel(cross(cur), id)
	println("after cancel", rk.Status(id))

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	rk.Refund(cross(cur), id)
	println("refunded ok")
}

// Output:
// chipped open
// after cancel canceled
// refunded ok
