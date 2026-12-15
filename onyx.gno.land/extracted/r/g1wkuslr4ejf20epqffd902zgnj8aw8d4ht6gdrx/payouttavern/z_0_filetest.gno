// PKGPATH: gno.land/r/demo/payouttavern/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern"
)

// Happy path: 2 GNOT across 50/30/20 milestones, 20% collaborator split,
// scores 90 / (reject then) 100 / 60. Every ugnot must be accounted for.
func main(cur realm) {
	poster := chain.PackageAddress("gno.land/r/demo/payouttavern/main")
	hunter := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	collab := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 3000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	id := payouttavern.CreateBounty(cross(cur), "Edit my launch clip", "30s vertical, captions", "50,30,20", "Draft,Revision,Publish", 100000, 100)
	println("bounty id:", id)
	println("realm locked:", banker_.GetCoin(realmAddr, "ugnot"))

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	payouttavern.ClaimBounty(cross(cur), id)
	payouttavern.SetSplit(cross(cur), id, collab, 2000)
	payouttavern.SubmitProof(cross(cur), id, "sha256:draft-v1")

	// Milestone 1 (1 GNOT) scored 90: pays 900k, split 720k/180k, 100k refund.
	testing.SetRealm(testing.NewUserRealm(poster))
	payouttavern.Review(cross(cur), id, 90)
	println("after m1 hunter:", banker_.GetCoin(hunter, "ugnot"))
	println("after m1 collab:", banker_.GetCoin(collab, "ugnot"))
	println("after m1 poster:", banker_.GetCoin(poster, "ugnot"))

	// Milestone 2 (0.6 GNOT): rejected once, then scored 100.
	testing.SetRealm(testing.NewUserRealm(hunter))
	payouttavern.SubmitProof(cross(cur), id, "sha256:revision-v1")
	testing.SetRealm(testing.NewUserRealm(poster))
	payouttavern.Review(cross(cur), id, 50)
	println("after reject current:", payouttavern.GetBounty(cross(cur), id).Current)
	testing.SetRealm(testing.NewUserRealm(hunter))
	payouttavern.SubmitProof(cross(cur), id, "sha256:revision-v2")
	testing.SetRealm(testing.NewUserRealm(poster))
	payouttavern.Review(cross(cur), id, 100)

	// Milestone 3 (0.4 GNOT) scored 60: pays 240k, refunds 160k, bounty done.
	testing.SetRealm(testing.NewUserRealm(hunter))
	payouttavern.SubmitProof(cross(cur), id, "sha256:published")
	testing.SetRealm(testing.NewUserRealm(poster))
	payouttavern.Review(cross(cur), id, 60)

	b := payouttavern.GetBounty(cross(cur), id)
	println("final status:", b.Status)
	println("final locked:", b.Locked)
	println("hunter balance:", banker_.GetCoin(hunter, "ugnot"))
	println("collab balance:", banker_.GetCoin(collab, "ugnot"))
	println("poster balance:", banker_.GetCoin(poster, "ugnot"))
	println("realm balance:", banker_.GetCoin(realmAddr, "ugnot"))
	rep := payouttavern.ReputationOf(cross(cur), hunter)
	println("hunter points:", rep.Points)
	println("hunter milestones paid:", rep.MilestonesPaid)
	println("hunter bounties done:", rep.BountiesDone)
	st := payouttavern.Stats(cross(cur))
	println("stats paid out:", st.PaidOut)
	println("stats refunded:", st.Refunded)
}

// Output:
// bounty id: 1
// realm locked: 2000000
// after m1 hunter: 720000
// after m1 collab: 180000
// after m1 poster: 1100000
// after reject current: 1
// final status: 2
// final locked: 0
// hunter balance: 1392000
// collab balance: 348000
// poster balance: 1260000
// realm balance: 0
// hunter points: 250
// hunter milestones paid: 3
// hunter bounties done: 1
// stats paid out: 1740000
// stats refunded: 260000
