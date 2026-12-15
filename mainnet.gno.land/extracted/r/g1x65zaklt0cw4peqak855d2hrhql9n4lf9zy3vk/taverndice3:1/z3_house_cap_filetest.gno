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

	// Bankroll 1000ugnot cannot cover a Seven bet's 4700ugnot profit
	// liability under the quarter-of-unreserved cap: must abort.
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.FundBankroll(cross(cur))
	roundID := taverndice3.HouseCommit(cross(cur), taverndice3.CommitOf("house-secret"))

	testing.SetRealm(testing.NewUserRealm(player))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.HouseBet(cross(cur), roundID, 1, 1000, taverndice3.CommitOf("player-secret"))
}

// Error:
// bet exceeds the bankroll cap
