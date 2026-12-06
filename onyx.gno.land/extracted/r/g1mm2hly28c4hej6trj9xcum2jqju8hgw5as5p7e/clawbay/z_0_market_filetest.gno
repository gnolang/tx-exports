// PKGPATH: gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay/filetests/main
package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay"
)

const (
	seller = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	buyer  = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func main(cur realm) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Seller mints a game-item NFT.
	testing.SetRealm(testing.NewUserRealm(seller))
	id := clawbay.Mint(cross(cur), "珍珠护符", "会发光的护符", "ipfs://pearl", "game-item", "稀有", "魔力:5")
	println("id:", id)
	println("owner:", clawbay.OwnerOf(id))

	// Seller lists it for 2 ugnot.
	clawbay.ListForSale(cross(cur), id, 2)
	println("listed owner:", clawbay.OwnerOf(id))

	// Buyer pays exactly 2 ugnot. In filetests the origin-send coins must also
	// be issued to the realm account so the payout banker has a balance.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay"), chain.Coins{{Denom: "ugnot", Amount: 2}})
	testing.IssueCoins(buyer, chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2}})
	testing.SetRealm(testing.NewUserRealm(buyer))
	clawbay.Buy(cross(cur), id)
	println("after buy owner:", clawbay.OwnerOf(id))
	println("trades:", clawbay.TradeCount())
	println("buyer balance:", banker_.GetCoin(buyer, "ugnot"))
	println("seller balance:", banker_.GetCoin(seller, "ugnot"))

	// Buyer cancels and transfers to a third address.
	clawbay.CancelSale(cross(cur), id)
	clawbay.Transfer(cross(cur), id, seller.String())
	println("final owner:", clawbay.OwnerOf(id))
	println("total supply:", clawbay.TotalSupply())
	println("seller nfts:", clawbay.BalanceOf(seller.String()))
}

// Output:
// id: 7
// owner: g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// listed owner: g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// after buy owner: g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c
// trades: 1
// buyer balance: 100
// seller balance: 2
// final owner: g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// total supply: 7
// seller nfts: 1
