// PKGPATH: gno.land/r/demo/main

// A composer cannot tip their own tune.
package main

import (
	"chain"
	"testing"

	minstrel "gno.land/r/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/minstrel/v1"
)

func main(cur realm) {
	alice := address("g1g3lsfxhvaqgdv4ccemwpnms4fv6t3aq3p5z6u7")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := minstrel.Publish(cross(cur), "Tip jar tune", 120, "C4", "", "", "")
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	minstrel.Tip(cross(cur), id)
}

// Error:
// you cannot tip your own song
