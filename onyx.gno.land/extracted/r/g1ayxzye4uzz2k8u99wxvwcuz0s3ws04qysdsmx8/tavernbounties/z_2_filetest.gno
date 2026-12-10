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
	hunter := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	realmAddr := chain.PackageAddress("gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties")

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 100000}})

	// Poster posts with a short deadline (10 blocks).
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 900}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 900}})
	id := tavernbounties.PostBounty(cross(cur), "Silent poster", "Poster will ignore the proof.", 900, 10)
	println("posted bounty id:", id)

	// Hunter claims and submits proof.
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	tavernbounties.ClaimBounty(cross(cur), id)
	tavernbounties.SubmitProof(cross(cur), id, "work done, poster silent")
	println("status after proof:", tavernbounties.GetBounty(cross(cur), id).Status)

	// Poster never releases. Hunter waits past the deadline and claims.
	testing.SkipHeights(20)
	tavernbounties.ClaimTimeout(cross(cur), id)
	println("status after timeout claim:", tavernbounties.GetBounty(cross(cur), id).Status)
	println("hunter balance:", banker_.GetCoin(hunter, "ugnot"))
	println("realm balance:", banker_.GetCoin(realmAddr, "ugnot"))
}

// Output:
// posted bounty id: 1
// status after proof: 2
// status after timeout claim: 3
// hunter balance: 900
// realm balance: 0
