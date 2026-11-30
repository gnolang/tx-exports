// PKGPATH: gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/main

package main

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	questboard "gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2"
)

// A payment that exceeds the realm's balance aborts the whole call:
// expiry tries to refund 5,000,000ugnot from a board holding 100ugnot,
// the bank refuses, and the transaction fails instead of half-applying.
func main(cur realm) {
	board := chain.PackageAddress("gno.land/r/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/questboard2")
	poster := testutils.TestAddress("poster")

	testing.IssueCoins(board, chain.Coins{{Denom: "ugnot", Amount: 100}})

	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	id := questboard.PostQuest(cross(cur), "Too big", "", 5000000, 150, 50)
	println("posted quest:", id)

	testing.SetHeight(200)
	questboard.ExpireQuest(cross(cur), id)
	println("expired")
}

// Error:
// source address g1uhwtlz0pt2u3nndgsgzvkp8nacj8v0jtze0802 has 100ugnot; cannot send 5000000ugnot
