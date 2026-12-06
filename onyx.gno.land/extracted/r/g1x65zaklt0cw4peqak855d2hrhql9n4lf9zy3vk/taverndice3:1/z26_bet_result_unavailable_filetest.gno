// PKGPATH: gno.land/r/test
package test

import (
	"strings"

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

	// An unresolved bet is pending: no dice and no secrets, though
	// both commitments are already public.
	fields := strings.Fields(taverndice3.BetResult(betID))
	println(fields[2] + " " + fields[3]) // result pending
	println(fields[11])                  // dice value
	println(fields[17])                  // secreth value
	println(fields[19])                  // secretp value
}

// Output:
// result pending
// -
// -
// -
