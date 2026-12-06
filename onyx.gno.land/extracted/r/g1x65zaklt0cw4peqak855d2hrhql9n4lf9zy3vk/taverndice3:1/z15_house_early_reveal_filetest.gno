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

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	taverndice3.FundBankroll(cross(cur))
	roundID := taverndice3.HouseCommit(cross(cur), taverndice3.CommitOf("house-secret"))

	// Betting is still open (height <= BetDeadline): the house must not
	// reveal its secret yet.
	taverndice3.HouseReveal(cross(cur), roundID, "house-secret")
}

// Error:
// betting still open
