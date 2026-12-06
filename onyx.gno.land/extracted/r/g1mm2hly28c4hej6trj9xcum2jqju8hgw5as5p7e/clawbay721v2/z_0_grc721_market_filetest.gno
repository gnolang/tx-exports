// PKGPATH: gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay721v2/filetests/main
package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay721v2"
)

const (
	seller = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	buyer  = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func main(cur realm) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Standard GRC721 getters Adena relies on.
	println("name:", clawbay721.Name())
	println("symbol:", clawbay721.Symbol())

	// Seller mints an NFT; the realm holds it, seller is the creator.
	testing.SetRealm(testing.NewUserRealm(seller))
	id := clawbay721.Mint(cross(cur), "Coral Sentinel", "A guard lobster", "https://nomadlab.site/market/assets/lobsters/L001.jpg", "lobster", "Epic", "Role:Guard;Power:9")
	println("id:", id)
	println("token uri:", clawbay721.TokenURI(id))
	println("supply:", clawbay721.TotalSupply())

	// List at 2 ugnot.
	clawbay721.ListForSale(cross(cur), id, 2)

	// Buyer pays exactly 2 ugnot.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay721v2"), chain.Coins{{Denom: "ugnot", Amount: 2}})
	testing.IssueCoins(buyer, chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2}})
	testing.SetRealm(testing.NewUserRealm(buyer))
	clawbay721.Buy(cross(cur), id)
	println("after buy owner:", clawbay721.OwnerOfString(id))
	println("trades:", clawbay721.TradeCount())
	println("buyer nfts:", clawbay721.BalanceOfString(buyer.String()))

	// GetAllPiped stays frontend-compatible; price resets after sale.
	println("piped:", clawbay721.GetAllPiped())

	// Buyer transfers onward.
	clawbay721.Transfer(cross(cur), id, seller.String())
	println("final owner:", clawbay721.OwnerOfString(id))
}

// Output:
// name: ClawBay
// symbol: CLAW
// id: 1
// token uri: https://nomadlab.site/market/assets/lobsters/L001.jpg
// supply: 1
// after buy owner: g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c
// trades: 1
// buyer nfts: 1
// piped: 1|Coral Sentinel|A guard lobster|https://nomadlab.site/market/assets/lobsters/L001.jpg|lobster|Epic|Role:Guard Power:9|g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0|g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c|0|0
// final owner: g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
