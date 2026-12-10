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
	hunter2 := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties")

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 100000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 500}})
	id := tavernbounties.PostBounty(cross(cur), "One job only", "First come, first served.", 500, 100)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	tavernbounties.ClaimBounty(cross(cur), id)

	// A second hunter tries to claim the same bounty: must fail.
	testing.SetRealm(testing.NewUserRealm(hunter2))
	tavernbounties.ClaimBounty(cross(cur), id)
}

// Error:
// bounty is not open
