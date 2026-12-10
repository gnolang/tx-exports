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

	// Poster posts a bounty with 1200 ugnot escrow.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1200}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1200}})
	id := tavernbounties.PostBounty(cross(cur), "Changed my mind", "No longer needed.", 1200, 100)
	println("status after post:", tavernbounties.GetBounty(cross(cur), id).Status)
	println("poster balance after post:", banker_.GetCoin(poster, "ugnot"))

	// Poster cancels before anyone claims: full refund.
	tavernbounties.CancelBounty(cross(cur), id)
	println("status after cancel:", tavernbounties.GetBounty(cross(cur), id).Status)
	println("poster balance after cancel:", banker_.GetCoin(poster, "ugnot"))
	println("realm balance after cancel:", banker_.GetCoin(realmAddr, "ugnot"))
}

// Output:
// status after post: 0
// poster balance after post: 98800
// status after cancel: 4
// poster balance after cancel: 100000
// realm balance after cancel: 0
