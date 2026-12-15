// PKGPATH: gno.land/r/test
package test

import (
	"encoding/hex"
	"strings"

	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")
	opponent := chain.PackageAddress("gno.land/r/test/opponent")
	pkgAddr := chain.PackageAddress("gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3")

	// Escrow both stakes at the realm address so the timeout pot
	// can pay.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 2000}})

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf("alpha-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	taverndice3.AcceptDuel(cross(cur), id, taverndice3.CommitOf("beta-secret"))

	// Only the challenger reveals; past the reveal deadline the
	// timeout pays them the pot without any dice being rolled.
	testing.SetRealm(testing.NewUserRealm(challenger))
	taverndice3.Reveal(cross(cur), id, "alpha-secret")
	testing.SetHeight(1000000)
	taverndice3.ClaimTimeout(cross(cur), id)

	fields := strings.Fields(taverndice3.DuelResult(id))
	println(fields[3])  // result value
	println(fields[5])  // dicec value
	println(fields[17]) // secreto value
	side := "none"
	if fields[13] == challenger.String() {
		side = "challenger"
	} else if fields[13] == opponent.String() {
		side = "opponent"
	}
	println(side)
	// The reported challenger secret must verify against the
	// reported commitment in the same line.
	raw, err := hex.DecodeString(fields[15])
	if err == nil && taverndice3.CommitOf(string(raw)) == fields[19] {
		println("commit-ok")
	} else {
		println("commit-bad")
	}
}

// Output:
// timeout-c
// -
// -
// challenger
// commit-ok
