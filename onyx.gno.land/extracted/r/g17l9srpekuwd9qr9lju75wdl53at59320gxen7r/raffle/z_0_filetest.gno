// PKGPATH: gno.land/r/demo/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	raffle "gno.land/r/g17l9srpekuwd9qr9lju75wdl53at59320gxen7r/raffle"
)

func main(cur realm) {
	raffleAddr := chain.PackageAddress("gno.land/r/g17l9srpekuwd9qr9lju75wdl53at59320gxen7r/raffle")
	buyer1 := address("g1qyqszqgpqyqszqgpqyqszqgpqyqszqgpp0aavc")
	buyer2 := address("g1qgpqyqszqgpqyqszqgpqyqszqgpqyqszstmc8w")

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// buyer1 buys a ticket: model the -send landing by issuing the
	// ticket price to the realm, and set the OriginSend envelope.
	testing.IssueCoins(raffleAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	testing.SetRealm(testing.NewUserRealm(buyer1))
	raffle.BuyTicket(cross(cur))
	println("sold after buy1:", raffle.TicketsSold())
	println("pot after buy1:", raffle.PotSize())
	println("realm balance after buy1:", banker_.GetCoin(raffleAddr, "ugnot"))

	// buyer1 refunds: ticket removed, 1 GNOT back.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(buyer1))
	raffle.Refund(cross(cur))
	println("sold after refund:", raffle.TicketsSold())
	println("buyer1 balance after refund:", banker_.GetCoin(buyer1, "ugnot"))
	println("realm balance after refund:", banker_.GetCoin(raffleAddr, "ugnot"))

	// buyer2 buys: round continues with the new holder.
	testing.IssueCoins(raffleAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	testing.SetRealm(testing.NewUserRealm(buyer2))
	raffle.BuyTicket(cross(cur))
	println("sold after buy2:", raffle.TicketsSold())
	println("holder0:", raffle.TicketHolder(0))
}

// Output:
// sold after buy1: 1
// pot after buy1: 1000000
// realm balance after buy1: 1000000
// sold after refund: 0
// buyer1 balance after refund: 1000000
// realm balance after refund: 0
// sold after buy2: 1
// holder0: g1qgpqyqszqgpqyqszqgpqyqszqgpqyqszstmc8w
