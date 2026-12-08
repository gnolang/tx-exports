// PKGPATH: gno.land/r/dev/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/dev/gavel"
)

// End-to-end lifecycle: list -> bid -> outbid (with refund) -> settle.
func main(cur realm) {
	pkgAddr := chain.PackageAddress("gno.land/r/dev/gavel")
	seller := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	carol := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	rb := banker.NewReadonlyBanker()

	// Simulate the escrow the realm accumulates from bids on a real chain.
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100000000)))
	testing.SetHeight(1000)

	testing.SetRealm(testing.NewUserRealm(seller))
	println(gavel.ListTreasure(cross(cur), "The Doomhammer Stein", "It hums near orcs.", 500000, 100))

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 600000)))
	println(gavel.Bid(cross(cur), 1))

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 700000)))
	println(gavel.Bid(cross(cur), 1))
	println("bob balance after outbid (refund):", rb.GetCoin(bob, "ugnot"))

	testing.SetHeight(1100)
	testing.SetRealm(testing.NewUserRealm(bob))
	println(gavel.Settle(cross(cur), 1))
	println("seller balance after settle:", rb.GetCoin(seller, "ugnot"))

	_, settled, volume, till, _ := gavel.GetStats()
	println("settled:", settled, "volume:", volume, "till:", till)
}

// Output:
// auction #1 listed: "The Doomhammer Stein" opens at 0.5 GNOT, ends at block 1100
// bid placed on auction #1: 0.6 GNOT (bid #1)
// bid placed on auction #1: 0.7 GNOT (bid #2)
// bob balance after outbid (refund): 600000
// auction #1 settled: 0.7 GNOT from g1wdjk…jtjc; seller received 0.686 GNOT (house fee 0.014 GNOT)
// seller balance after settle: 686000
// settled: 1 volume: 700000 till: 14000
