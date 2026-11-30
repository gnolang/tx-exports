// PKGPATH: gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/main

package main

import (
	"chain"
	"testing"

	questboard "gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2"
)

// Negative test for PostQuest's direct-user-call guard: this main is
// itself a realm, so calling PostQuest from here is exactly the
// intermediate-realm shape the guard exists to refuse — a realm must
// not be able to post a quest against coins it merely declares,
// spending the board's pre-existing balance. The call must abort with
// the guard's refusal, so no quest is created and no liability booked.
func main(cur realm) {
	board := chain.PackageAddress("gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2")

	testing.IssueCoins(board, chain.Coins{{Denom: "ugnot", Amount: 1000000000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})

	questboard.PostQuest(cross(cur), "Phantom quest", "No user sent these coins.", 5000000, 1000000, 50)
	println("NOT BLOCKED")
}

// Error:
// only direct user calls can post quests
