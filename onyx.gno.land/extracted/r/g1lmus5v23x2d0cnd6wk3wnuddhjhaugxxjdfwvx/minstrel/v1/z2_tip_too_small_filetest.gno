// PKGPATH: gno.land/r/demo/main

// A tip below 1000ugnot is refused.
package main

import (
	"chain"
	"testing"

	minstrel "gno.land/r/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/minstrel/v1"
)

func main(cur realm) {
	alice := address("g1g3lsfxhvaqgdv4ccemwpnms4fv6t3aq3p5z6u7")
	bob := address("g1u0sp7xxrzu2x4vpmdcv5dwpcwkcvjlql9vufnf")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := minstrel.Publish(cross(cur), "Tip jar tune", 120, "C4", "", "", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.Coins{{"ugnot", 10}})
	minstrel.Tip(cross(cur), id)
}

// Error:
// send at least 1000ugnot (0.001 GNOT) with Tip, and nothing but ugnot
