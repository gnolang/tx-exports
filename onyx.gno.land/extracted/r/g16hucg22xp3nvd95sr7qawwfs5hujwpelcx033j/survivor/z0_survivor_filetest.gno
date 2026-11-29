// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/survivor"
)

var (
	creator    = testutils.TestAddress("creator")
	alice      = testutils.TestAddress("alice")
	bob        = testutils.TestAddress("bob")
	realmAddr  = chain.PackageAddress("gno.land/r/survivor")
	readonlyBk = banker.NewReadonlyBanker()
)

func main(cur realm) {
	testing.SetHeight(1000)
	testing.IssueCoins(creator, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(alice, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(bob, chain.Coins{{"ugnot", 100_000_000}})

	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	id := survivor.CreateSeason(cross(cur), "Demo Season", 2)
	// The test machine does not credit the realm for an origin send,
	// the chain does. Mirror it so payouts have funds to send.
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 5_000_000}})
	fmt.Println("season:", id)
	info := survivor.GetSeason(id)
	fmt.Println("pot:", info.Pot)
	fmt.Println("end height:", info.EndHeight)
	fmt.Println("realm balance:", readonlyBk.GetCoin(realmAddr, "ugnot"))

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	survivor.Stake(cross(cur), id)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 10_000_000}})
	fmt.Println("alice staked:", survivor.GetPlayer(id, alice).Staked)
	fmt.Println("realm balance:", readonlyBk.GetCoin(realmAddr, "ugnot"))

	testing.SetOriginCaller(alice)
	survivor.CheckIn(cross(cur), id)
	p := survivor.GetPlayer(id, alice)
	fmt.Println("alice day 0 points:", p.Points)
	fmt.Println("alice day 0 tickets:", p.Tickets)

	testing.SetHeight(1100)
	testing.SetOriginCaller(alice)
	survivor.CheckIn(cross(cur), id)
	p = survivor.GetPlayer(id, alice)
	fmt.Println("alice day 1 streak:", p.Streak)
	fmt.Println("alice day 1 points:", p.Points)
	fmt.Println("alice day 1 tickets:", p.Tickets)

	testing.SetOriginCaller(bob)
	survivor.CheckIn(cross(cur), id)
	fmt.Println("bob day 1 points:", survivor.GetPlayer(id, bob).Points)
	fmt.Println("bob day 1 tickets:", survivor.GetPlayer(id, bob).Tickets)
	fmt.Println("season tickets:", survivor.GetSeason(id).Tickets)

	testing.SetOriginCaller(alice)
	survivor.Unstake(cross(cur), id)
	fmt.Println("alice staked after unstake:", survivor.GetPlayer(id, alice).Staked)
	fmt.Println("alice balance after unstake:", readonlyBk.GetCoin(alice, "ugnot"))

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	survivor.Stake(cross(cur), id)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 10_000_000}})
	fmt.Println("alice staked again:", survivor.GetPlayer(id, alice).Staked)

	testing.SetHeight(1200)
	testing.SetOriginCaller(creator)
	survivor.EndSeason(cross(cur), id)
	info = survivor.GetSeason(id)
	fmt.Println("season ended:", info.Ended)
	fmt.Println("winners:", len(info.Winners))
	fmt.Println("winner share:", info.WinnerShare)
	fmt.Println("alice balance after end:", readonlyBk.GetCoin(alice, "ugnot"))
	fmt.Println("bob balance after end:", readonlyBk.GetCoin(bob, "ugnot"))
	fmt.Println("realm balance after end:", readonlyBk.GetCoin(realmAddr, "ugnot"))
}

// Output:
// season: 0
// pot: 5000000
// end height: 1200
// realm balance: 5000000
// alice staked: true
// realm balance: 15000000
// alice day 0 points: 110
// alice day 0 tickets: 2
// alice day 1 streak: 2
// alice day 1 points: 230
// alice day 1 tickets: 4
// bob day 1 points: 110
// bob day 1 tickets: 1
// season tickets: 5
// alice staked after unstake: false
// alice balance after unstake: 110000000
// alice staked again: true
// season ended: true
// winners: 2
// winner share: 2500000
// alice balance after end: 112500000
// bob balance after end: 102500000
// realm balance after end: 10000000
