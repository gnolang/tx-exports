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

	// Past the reveal deadline the house reveal must be refused; only
	// the timeout path may settle the round from here.
	testing.SetHeight(1000000)
	testing.SetRealm(testing.NewUserRealm(owner))
	taverndice3.HouseReveal(cross(cur), roundID, "house-secret")
}

// Error:
// reveal window closed
