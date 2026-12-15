// PKGPATH: gno.land/r/demo/payouttavern/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern"
)

// Hard paths: 3 rejections refund milestone 1; a silent poster lets anyone
// auto-release milestone 2 in full after the review window.
func main(cur realm) {
	poster := chain.PackageAddress("gno.land/r/demo/payouttavern/main")
	hunter := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	anyone := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id := payouttavern.CreateBounty(cross(cur), "Thumbnail pack", "3 variants", "50,50", "Concepts,Finals", 100000, 10)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	payouttavern.ClaimBounty(cross(cur), id)

	// Milestone 1 rejected 3 times -> refunded, job advances.
	for round := 0; round < 3; round++ {
		testing.SetRealm(testing.NewUserRealm(hunter))
		payouttavern.SubmitProof(cross(cur), id, "sha256:concepts")
		testing.SetRealm(testing.NewUserRealm(poster))
		payouttavern.Review(cross(cur), id, 10)
	}
	b := payouttavern.GetBounty(cross(cur), id)
	println("after 3 rejects current:", b.Current)
	println("milestone1 status:", b.Milestones[0].Status)
	println("poster balance:", banker_.GetCoin(poster, "ugnot"))
	println("locked:", b.Locked)

	// Milestone 2: proof in, poster goes silent, window passes, anyone releases.
	testing.SetRealm(testing.NewUserRealm(hunter))
	payouttavern.SubmitProof(cross(cur), id, "sha256:finals")
	ctx := testing.GetContext()
	ctx.Height += 11
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(anyone))
	payouttavern.AutoRelease(cross(cur), id)

	b = payouttavern.GetBounty(cross(cur), id)
	println("final status:", b.Status)
	println("hunter balance:", banker_.GetCoin(hunter, "ugnot"))
	println("realm balance:", banker_.GetCoin(realmAddr, "ugnot"))
	rep := payouttavern.ReputationOf(cross(cur), hunter)
	println("hunter points:", rep.Points)
	println("hunter earned:", rep.Earned)
}

// Output:
// after 3 rejects current: 1
// milestone1 status: 3
// poster balance: 500000
// locked: 500000
// final status: 2
// hunter balance: 500000
// realm balance: 0
// hunter points: 80
// hunter earned: 500000
