// PKGPATH: gno.land/r/demo/forgemarket

// Cross-realm composability test: an external realm obtains forge.Token(),
// builds a RealmTeller bound to its own address, is refused before approval,
// moves an owner's forge items once approved via forge.SetApprovalForAll, and
// is refused again after revocation.
package forgemarket

import (
	"testing"

	"gno.land/p/g1j9c3manpp89kdyhjjqqyugty70kjy5w4sw9y0m/grc1155/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1j9c3manpp89kdyhjjqqyugty70kjy5w4sw9y0m/forge/v1"
)

func main(cur realm) {
	player := testutils.TestAddress("market-player")
	buyer := testutils.TestAddress("market-buyer")
	market := cur.Address()

	// Player gathers wood + ore directly on the forge.
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(player))
	forge.Gather(cross(cur))

	// Market realm obtains forge's *grc1155.Token and a RealmTeller bound to
	// its own package address.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/forgemarket"))
	rt := forge.Token().RealmTeller(0, cur)

	// Without approval, the market cannot pull the player's wood.
	err := rt.TransferFrom(0, cur, player, buyer, "wood", 1)
	println("unapproved refused:", err == grc1155.ErrCallerIsNotOwnerOrApproved)

	// Player approves the market realm.
	testing.SetRealm(testing.NewUserRealm(player))
	forge.SetApprovalForAll(cross(cur), market, true)

	// Now the market moves 1 wood + 1 ore in a single atomic batch.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/forgemarket"))
	err = rt.BatchTransferFrom(0, cur, player, buyer,
		[]grc1155.TokenID{"wood", "ore"}, []int64{1, 1})
	println("approved batch ok:", err == nil)

	bw, _ := forge.Token().BalanceOf(buyer, "wood")
	bo, _ := forge.Token().BalanceOf(buyer, "ore")
	println("buyer wood/ore:", bw, bo)

	// Player revokes approval; market is blocked again.
	testing.SetRealm(testing.NewUserRealm(player))
	forge.SetApprovalForAll(cross(cur), market, false)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/forgemarket"))
	err = rt.TransferFrom(0, cur, player, buyer, "wood", 1)
	println("revoked refused:", err == grc1155.ErrCallerIsNotOwnerOrApproved)
}

// Output:
// unapproved refused: true
// approved batch ok: true
// buyer wood/ore: 1 1
// revoked refused: true
