// PKGPATH: gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/main

package main

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	questboard "gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2"
)

// Full lifecycle through the realm's public entry points, including
// PostQuest's direct-user-call guard: post, claim, submit, approve.
func main(cur realm) {
	board := chain.PackageAddress("gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2")
	poster := testutils.TestAddress("poster")
	claimant := testutils.TestAddress("claimant")

	testing.IssueCoins(board, chain.Coins{{Denom: "ugnot", Amount: 1000000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	id := questboard.PostQuest(cross(cur), "Sweep the tavern floor", "Every corner.", 5000000, 1000000, 50)
	println("posted quest:", id)
	println("escrow liability:", questboard.Liability())

	testing.SetRealm(testing.NewUserRealm(claimant))
	questboard.ClaimQuest(cross(cur), id)
	questboard.SubmitQuest(cross(cur), id, "https://example.com/swept")
	println("submitted")

	testing.SetRealm(testing.NewUserRealm(poster))
	questboard.ApproveQuest(cross(cur), id)
	println("approved; liability:", questboard.Liability())
	println(questboard.Render("profile/" + claimant.String()))
}

// Output:
// posted quest: 1
// escrow liability: 5000000
// submitted
// approved; liability: 0
// # Profile g1vdkxz6tdv9h8gh6lta047h6lta047h6l4au2hf
//
// - quests completed: 1
// - earned: 5000000ugnot
// - quests funded: 0
// - funded: 0ugnot
