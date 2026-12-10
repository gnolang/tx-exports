// PKGPATH: gno.land/r/demo/tavernbounties/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties"
)

func main(cur realm) {
	poster := chain.PackageAddress("gno.land/r/demo/tavernbounties/main")
	realmAddr := chain.PackageAddress("gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties")

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 100000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	// Poster declares a 1000 reward but only sends 500: must fail.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 500}})
	tavernbounties.PostBounty(cross(cur), "Short payment", "Reward says 1000, sent 500.", 1000, 100)
}

// Error:
// must send exactly the reward in ugnot with this call
