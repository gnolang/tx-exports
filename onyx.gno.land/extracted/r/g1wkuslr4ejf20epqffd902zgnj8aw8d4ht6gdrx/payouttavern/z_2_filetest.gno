// PKGPATH: gno.land/r/demo/payouttavern/main

package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern"
)

// Safety exits: cancel refunds an unclaimed bounty; reclaim refunds a
// claimed bounty whose work deadline passed with no proof waiting.
// Render board/leaderboard/help must contain the live data.
func main(cur realm) {
	poster := chain.PackageAddress("gno.land/r/demo/payouttavern/main")
	hunter := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	realmAddr := chain.PackageAddress("gno.land/r/g1wkuslr4ejf20epqffd902zgnj8aw8d4ht6gdrx/payouttavern")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 2000000}})

	// Bounty A: posted then cancelled while open.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 700000}})
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 700000}})
	a := payouttavern.CreateBounty(cross(cur), "Cancelled job", "", "100", "", 1000, 100)
	payouttavern.CancelBounty(cross(cur), a)
	println("a status:", payouttavern.GetBounty(cross(cur), a).Status)
	println("poster after cancel:", banker_.GetCoin(poster, "ugnot"))

	// Bounty B: claimed, hunter never delivers, deadline passes, reclaim.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300000}})
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 300000}})
	bid := payouttavern.CreateBounty(cross(cur), "Ghosted job", "", "60,40", "Part 1,Part 2", 10, 100)
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	payouttavern.ClaimBounty(cross(cur), bid)
	ctx := testing.GetContext()
	ctx.Height += 11
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(poster))
	payouttavern.ReclaimExpired(cross(cur), bid)
	println("b status:", payouttavern.GetBounty(cross(cur), bid).Status)
	println("poster final:", banker_.GetCoin(poster, "ugnot"))
	println("realm final:", banker_.GetCoin(realmAddr, "ugnot"))

	board := payouttavern.Render("")
	println("board has tavern:", strings.Contains(board, "Payout Tavern"))
	println("board lists cancelled:", strings.Contains(board, "Cancelled job"))
	println("help has autorelease:", strings.Contains(payouttavern.Render("help"), "AutoRelease"))
	println("detail has milestones:", strings.Contains(payouttavern.Render("bounty/2"), "Part 1"))
}

// Output:
// a status: 3
// poster after cancel: 2000000
// b status: 4
// poster final: 2000000
// realm final: 0
// board has tavern: true
// board lists cancelled: true
// help has autorelease: true
// detail has milestones: true
