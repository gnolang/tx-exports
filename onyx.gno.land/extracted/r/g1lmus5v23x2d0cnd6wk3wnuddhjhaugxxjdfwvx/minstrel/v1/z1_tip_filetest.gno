// PKGPATH: gno.land/r/demo/main

// A tip is forwarded to the composer in the same transaction; the realm
// keeps nothing.
package main

import (
	"chain"
	"chain/banker"
	"testing"

	minstrel "gno.land/r/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/minstrel/v1"
)

func main(cur realm) {
	alice := address("g1g3lsfxhvaqgdv4ccemwpnms4fv6t3aq3p5z6u7")
	bob := address("g1u0sp7xxrzu2x4vpmdcv5dwpcwkcvjlql9vufnf")
	realmAddr := chain.PackageAddress("gno.land/r/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/minstrel/v1")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := minstrel.Publish(cross(cur), "Tip jar tune", 120, "C4 E4 G4", "", "", "")

	// Bob sends 2 GNOT with Tip. The coins reach the realm first, as they
	// would on chain, and the realm passes them on.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 2000000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 2000000}})
	minstrel.Tip(cross(cur), id)

	bk := banker.NewReadonlyBanker()
	println("alice:", bk.GetCoins(alice))
	println("realm:", bk.GetCoins(realmAddr))
	s, _ := minstrel.GetSong(id)
	println("song tips:", s.Tips)
}

// Output:
// alice: 2000000ugnot
// realm:
// song tips: 2000000
