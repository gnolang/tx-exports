// PKGPATH: gno.land/r/test
package test

import (
	"strings"

	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")
	opponent := chain.PackageAddress("gno.land/r/test/opponent")
	pkgAddr := chain.PackageAddress("gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3")

	// Escrow both stakes at the realm address so settlement can pay.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 2000}})

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf("alpha-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.AcceptDuel(cross(cur), id, taverndice3.CommitOf("beta-secret"))

	testing.SetRealm(testing.NewUserRealm(challenger))
	taverndice3.Reveal(cross(cur), id, "alpha-secret")
	testing.SetRealm(testing.NewUserRealm(opponent))
	taverndice3.Reveal(cross(cur), id, "beta-secret")

	// alpha-secret/beta-secret roll 6+3=9 for the challenger and
	// 4+4=8 for the opponent: challenger wins. Print the result
	// sub-status, the dice, and the winning side (addresses are
	// harness-issued, so report the side, not the bech32 string).
	fields := strings.Fields(taverndice3.DuelResult(id))
	println(fields[3])                       // result value
	println(fields[5] + "=" + fields[7])     // dicec=sumc
	println(fields[9] + "=" + fields[11])    // diceo=sumo
	side := "tie"
	if fields[13] == challenger.String() {
		side = "challenger"
	} else if fields[13] == opponent.String() {
		side = "opponent"
	}
	println(side)
}

// Output:
// settled
// 6+3=9
// 4+4=8
// challenger
