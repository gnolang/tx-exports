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

	// Poster posts a bounty with 1000 ugnot escrow.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := tavernbounties.PostBounty(cross(cur), "Fix the tavern sign", "Repaint the wooden sign by the door.", 1000, 100)
	println("posted bounty id:", id)
	println("status after post:", tavernbounties.GetBounty(cross(cur), id).Status)

	// Hunter claims.
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	tavernbounties.ClaimBounty(cross(cur), id)
	println("status after claim:", tavernbounties.GetBounty(cross(cur), id).Status)

	// Hunter submits proof.
	tavernbounties.SubmitProof(cross(cur), id, "photo: https://example.test/sign.jpg")
	println("status after proof:", tavernbounties.GetBounty(cross(cur), id).Status)

	// Poster releases; the realm pays the hunter.
	testing.SetRealm(testing.NewUserRealm(poster))
	tavernbounties.ReleaseBounty(cross(cur), id)
	println("status after release:", tavernbounties.GetBounty(cross(cur), id).Status)

	// Balances: hunter got exactly 1000, realm is empty, poster kept the rest.
	println("hunter balance:", banker_.GetCoin(hunter, "ugnot"))
	println("realm balance:", banker_.GetCoin(realmAddr, "ugnot"))
	println("poster balance:", banker_.GetCoin(poster, "ugnot"))
}

// Output:
// posted bounty id: 1
// status after post: 0
// status after claim: 1
// status after proof: 2
// status after release: 3
// hunter balance: 1000
// realm balance: 0
// poster balance: 99000
