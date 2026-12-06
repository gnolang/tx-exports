// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	owner := taverndice3.Owner()
	if len(owner) == 0 {
		owner = chain.PackageAddress("gno.land/r/test/houseowner")
		testing.SetRealm(testing.NewUserRealm(owner))
		taverndice3.InitOwner(cross(cur))
	}
	player := chain.PackageAddress("gno.land/r/test/houseplayer")

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	taverndice3.FundBankroll(cross(cur))
	roundID := taverndice3.HouseCommit(cross(cur), taverndice3.CommitOf("house-secret"))

	testing.SetRealm(testing.NewUserRealm(player))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	betID := taverndice3.HouseBet(cross(cur), roundID, 2, 1000, taverndice3.CommitOf("player-secret"))
	taverndice3.PlayerReveal(cross(cur), betID, "player-secret")

	// The timeout lands first and finalizes the round; a house reveal
	// afterwards must be refused. IssueCoins funds the realm balance
	// the timeout payout draws from.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"), chain.Coins{{"ugnot", 101000}})
	testing.SetHeight(1000000)
	taverndice3.ClaimHouseTimeout(cross(cur), roundID)
	testing.SetRealm(testing.NewUserRealm(owner))
	taverndice3.HouseReveal(cross(cur), roundID, "house-secret")
}

// Error:
// round already finalized
