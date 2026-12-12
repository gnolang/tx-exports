// PKGPATH: gno.land/r/demo/roundpottest
// SEND: 100000000ugnot

package roundpottest

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/r/g17p6hclwtftr23k8zpz57l6zxztugxl7q42z4rv/roundpot"
)

func main(cur realm) {
	realmAddr := chain.PackageAddress("gno.land/r/g17p6hclwtftr23k8zpz57l6zxztugxl7q42z4rv/roundpot")
	mainaddr := chain.PackageAddress("gno.land/r/demo/roundpottest")
	alice := chain.PackageAddress("gno.land/r/demo/alice")
	bob := chain.PackageAddress("gno.land/r/demo/bob")
	carol := chain.PackageAddress("gno.land/r/demo/carol")
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Round 0: target 2 GNOT, 60 minutes, payee carol. Alice creates it.
	testing.SetRealm(testing.NewUserRealm(alice))
	id0 := roundpot.CreateRound(cross(cur), "Friday round", 2000000, 60, carol)
	println("round 0 id:", id0)

	// Alice contributes 1 GNOT.
	bk.SendCoins(mainaddr, realmAddr, chain.Coins{{"ugnot", 1000000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	res := roundpot.Contribute(cross(cur), 0)
	println("alice contribute:", res)
	println("alice in round 0:", roundpot.ContributionOf(0, alice))
	println("round 0 status:", roundpot.StatusOf(0))

	// Bob contributes the second 1 GNOT: target reached, pot pays out.
	bk.SendCoins(mainaddr, realmAddr, chain.Coins{{"ugnot", 1000000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	testing.SetRealm(testing.NewUserRealm(bob))
	res = roundpot.Contribute(cross(cur), 0)
	println("bob contribute:", res)
	println("carol balance:", bk.GetCoin(carol, "ugnot"))
	println("realm balance:", bk.GetCoin(realmAddr, "ugnot"))
	println("round 0 status:", roundpot.StatusOf(0))

	// Round 1: target 5 GNOT, 60 minutes, payee carol. Alice creates it.
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := roundpot.CreateRound(cross(cur), "Quiet night", 5000000, 60, carol)
	println("round 1 id:", id1)

	// Alice contributes 1 GNOT, then last call passes (721 blocks at
	// ~5s each is just over 60 minutes) and anyone may trigger refunds.
	bk.SendCoins(mainaddr, realmAddr, chain.Coins{{"ugnot", 1000000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	res = roundpot.Contribute(cross(cur), 1)
	println("alice contribute round 1:", res)
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(bob))
	res = roundpot.Refund(cross(cur), 1)
	println("bob refund round 1:", res)
	println("alice balance:", bk.GetCoin(alice, "ugnot"))
	println("realm balance:", bk.GetCoin(realmAddr, "ugnot"))
	println("round 1 status:", roundpot.StatusOf(1))

	// Round 2: created then cancelled by its creator while still empty.
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := roundpot.CreateRound(cross(cur), "Changed mind", 2000000, 60, carol)
	println("round 2 id:", id2)
	testing.SetRealm(testing.NewUserRealm(alice))
	res = roundpot.Cancel(cross(cur), 2)
	println("alice cancel round 2:", res)
	println("round 2 status:", roundpot.StatusOf(2))
	println("round count:", roundpot.RoundCount())
}

// Output:
// round 0 id: 0
// alice contribute: contributed
// alice in round 0: 1000000
// round 0 status: open
// bob contribute: paid: round reached its target, pot sent to the payee
// carol balance: 2000000
// realm balance: 0
// round 0 status: paid
// round 1 id: 1
// alice contribute round 1: contributed
// bob refund round 1: refunded
// alice balance: 1000000
// realm balance: 0
// round 1 status: refunded
// round 2 id: 2
// alice cancel round 2: cancelled
// round 2 status: cancelled
// round count: 3
