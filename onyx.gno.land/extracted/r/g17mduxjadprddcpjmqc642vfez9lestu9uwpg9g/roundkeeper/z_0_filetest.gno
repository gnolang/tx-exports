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

	host := testutils.TestAddress("host")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(host)); testing.SetOriginSend(nil)
	id := rk.OpenRound(cross(cur), "Pizza night", 20000000, 72)
	println("round", id, rk.Status(id))

	testing.SetRealm(testing.NewUserRealm(alice)); testing.SetOriginSend(chain.Coins{{"ugnot", 12000000}})
	rk.ChipIn(cross(cur), id)
	println("after alice", rk.Status(id))

	testing.SetRealm(testing.NewUserRealm(bob)); testing.SetOriginSend(chain.Coins{{"ugnot", 9000000}})
	rk.ChipIn(cross(cur), id)
	println("after bob", rk.Status(id))

	testing.SetRealm(testing.NewUserRealm(host)); testing.SetOriginSend(nil)
	rk.Claim(cross(cur), id)
	println("after claim", rk.Status(id))

	chipped, claimed := rk.Totals()
	println("totals", chipped, claimed)
	println("rounds", rk.RoundCount())
}

// Output:
// round 1 open
// after alice open
// after bob funded
// after claim claimed
// totals 21000000 21000000
// rounds 1
