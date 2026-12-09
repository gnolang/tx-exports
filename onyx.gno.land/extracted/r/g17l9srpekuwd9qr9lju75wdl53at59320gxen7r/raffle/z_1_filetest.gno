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
	buyers := []address{
		address("g1qyqszqgpqyqszqgpqyqszqgpqyqszqgpp0aavc"),
		address("g1qgpqyqszqgpqyqszqgpqyqszqgpqyqszstmc8w"),
		address("g1qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcr3m6ed0"),
		address("g1qszqgpqyqszqgpqyqszqgpqyqszqgpqy3tau2n"),
		address("g1q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9smuaqj"),
		address("g1qcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxpl6cty"),
		address("g1qurswpc8qurswpc8qurswpc8qurswpc8q0mep9"),
		address("g1pqyqszqgpqyqszqgpqyqszqgpqyqszqg0hfd9u"),
		address("g1pyysjzgfpyysjzgfpyysjzgfpyysjzgfw8gv0a"),
		address("g1pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2lrwfyt"),
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Ten different buyers fill the round, 1 GNOT each.
	for _, b := range buyers {
		testing.IssueCoins(raffleAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
		testing.SetRealm(testing.NewUserRealm(b))
		raffle.BuyTicket(cross(cur))
	}
	println("sold:", raffle.TicketsSold())
	println("full:", raffle.IsFull())
	println("seed:", raffle.GetDrawSeed())

	// The winner is fixed by the locked-in seed, before Draw is called.
	expected := raffle.TicketHolder(int(raffle.GetDrawSeed() % 10))
	println("expected winner:", expected)

	// Anyone draws; the whole 10 GNOT pot goes to the winner.
	raffle.Draw(cross(cur))
	println("round after draw:", raffle.GetRound())
	println("sold after draw:", raffle.TicketsSold())
	println("winners:", raffle.WinnersCount())
	println("winner0:", raffle.WinnerAt(0).Winner)
	println("winner0 pot:", raffle.WinnerAt(0).Pot)
	println("winner balance:", banker_.GetCoin(expected, "ugnot"))
	println("realm balance:", banker_.GetCoin(raffleAddr, "ugnot"))
}

// Output:
// sold: 10
// full: true
// seed: 123
// expected winner: g1qszqgpqyqszqgpqyqszqgpqyqszqgpqy3tau2n
// round after draw: 1
// sold after draw: 0
// winners: 1
// winner0: g1qszqgpqyqszqgpqyqszqgpqyqszqgpqy3tau2n
// winner0 pot: 10000000
// winner balance: 10000000
// realm balance: 0
