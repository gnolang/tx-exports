// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/quester"
)

var (
	creator    = testutils.TestAddress("creator")
	alice      = testutils.TestAddress("alice")
	bob        = testutils.TestAddress("bob")
	realmAddr  = chain.PackageAddress("gno.land/r/quester")
	readonlyBk = banker.NewReadonlyBanker()
)

func main(cur realm) {
	testing.SetHeight(1000)
	testing.IssueCoins(creator, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(alice, chain.Coins{{"ugnot", 100_000_000}})
	testing.IssueCoins(bob, chain.Coins{{"ugnot", 100_000_000}})

	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.Coins{{"ugnot", 100_000_000}})
	id := quester.CreateSeason(cross(cur), "Demo Season", 2)
	// The test machine does not credit the realm for an origin send,
	// the chain does. Mirror it so payouts have funds to send.
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 100_000_000}})
	fmt.Println("season:", id)
	info := quester.GetSeason(id)
	fmt.Println("pot:", info.Pot)
	fmt.Println("end height:", info.EndHeight)
	fmt.Println("realm balance:", readonlyBk.GetCoin(realmAddr, "ugnot"))

	// Alice stakes with Bob as referrer.
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	quester.Stake(cross(cur), id, bob)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 10_000_000}})
	fmt.Println("alice staked:", quester.GetPlayer(id, alice).Staked)
	fmt.Println("alice referrer is bob:", quester.GetPlayer(id, alice).Referrer == bob)
	fmt.Println("realm balance:", readonlyBk.GetCoin(realmAddr, "ugnot"))

	// Alice plays day 0. Chain pick is seeded by height 1000: rock.
	// Alice picks paper and wins. RPS pays only the win bonus.
	testing.SetOriginCaller(alice)
	pick, outcome := quester.PlayRPS(cross(cur), id, 1)
	p := quester.GetPlayer(id, alice)
	fmt.Println("alice day 0 chain pick:", pick)
	fmt.Println("alice day 0 outcome:", outcome)
	fmt.Println("alice day 0 points:", p.Points)
	fmt.Println("alice day 0 tickets:", p.Tickets)
	fmt.Println("alice day 0 streak:", p.Streak)
	fmt.Println("bob points after RPS:", quester.GetPlayer(id, bob).Points)

	// Alice checks in day 0. CheckIn owns the streak and base points,
	// and grants 1 spin credit.
	quester.CheckIn(cross(cur), id)
	p = quester.GetPlayer(id, alice)
	fmt.Println("alice day 0 check-in points:", p.Points)
	fmt.Println("alice day 0 check-in streak:", p.Streak)
	fmt.Println("alice spin credits:", p.SpinCredits)
	fmt.Println("bob points after check-in:", quester.GetPlayer(id, bob).Points)

	// Alice spins at height 1005, the first height that draws 10 GNOT.
	// A free spin must send nothing, so clear the origin send left over
	// from the stake call.
	testing.SetHeight(1005)
	testing.SetOriginSend(chain.Coins{})
	prize := quester.Spin(cross(cur), id)
	p = quester.GetPlayer(id, alice)
	fmt.Println("alice spin prize:", prize)
	fmt.Println("alice spin credits after spin:", p.SpinCredits)
	fmt.Println("alice last spin prize:", p.LastSpinPrize)
	fmt.Println("pot after spin:", quester.GetSeason(id).Pot)
	fmt.Println("alice balance after spin:", readonlyBk.GetCoin(alice, "ugnot"))

	// Alice has no credits left. She pays 5 GNOT for an extra spin at
	// height 1006, which draws empty. The 5 GNOT goes into the pot.
	testing.SetHeight(1006)
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	prize = quester.Spin(cross(cur), id)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 5_000_000}})
	p = quester.GetPlayer(id, alice)
	fmt.Println("alice paid spin prize:", prize)
	fmt.Println("alice spin credits after paid spin:", p.SpinCredits)
	fmt.Println("alice tickets after paid spin:", p.Tickets)
	fmt.Println("pot after paid spin:", quester.GetSeason(id).Pot)
	fmt.Println("alice balance after paid spin:", readonlyBk.GetCoin(alice, "ugnot"))

	testing.SetHeight(1100)
	testing.SetOriginCaller(alice)
	quester.CheckIn(cross(cur), id)
	pick, outcome = quester.PlayRPS(cross(cur), id, 2)
	p = quester.GetPlayer(id, alice)
	fmt.Println("alice day 1 chain pick:", pick)
	fmt.Println("alice day 1 outcome:", outcome)
	fmt.Println("alice day 1 streak:", p.Streak)
	fmt.Println("alice day 1 points:", p.Points)
	fmt.Println("alice day 1 tickets:", p.Tickets)
	fmt.Println("bob points day 1:", quester.GetPlayer(id, bob).Points)

	// Bob checks in and plays day 1. Chain pick is seeded by height
	// 1100: paper. Bob picks rock and loses.
	testing.SetOriginCaller(bob)
	quester.CheckIn(cross(cur), id)
	pick, outcome = quester.PlayRPS(cross(cur), id, 0)
	fmt.Println("bob day 1 chain pick:", pick)
	fmt.Println("bob day 1 outcome:", outcome)
	fmt.Println("bob day 1 points:", quester.GetPlayer(id, bob).Points)
	fmt.Println("bob day 1 tickets:", quester.GetPlayer(id, bob).Tickets)
	fmt.Println("season tickets:", quester.GetSeason(id).Tickets)

	testing.SetOriginCaller(alice)
	quester.Unstake(cross(cur), id)
	fmt.Println("alice staked after unstake:", quester.GetPlayer(id, alice).Staked)
	fmt.Println("alice balance after unstake:", readonlyBk.GetCoin(alice, "ugnot"))

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000}})
	quester.Stake(cross(cur), id, testutils.TestAddress("carol"))
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 10_000_000}})
	fmt.Println("alice staked again:", quester.GetPlayer(id, alice).Staked)
	fmt.Println("alice referrer still bob:", quester.GetPlayer(id, alice).Referrer == bob)

	testing.SetHeight(1200)
	testing.SetOriginCaller(creator)
	quester.EndSeason(cross(cur), id)
	info = quester.GetSeason(id)
	fmt.Println("season ended:", info.Ended)
	fmt.Println("winners:", len(info.Winners))
	fmt.Println("winner share:", info.WinnerShare)
	fmt.Println("alice balance after end:", readonlyBk.GetCoin(alice, "ugnot"))
	fmt.Println("bob balance after end:", readonlyBk.GetCoin(bob, "ugnot"))
	fmt.Println("realm balance after end:", readonlyBk.GetCoin(realmAddr, "ugnot"))
}

// Output:
// season: 0
// pot: 100000000
// end height: 1200
// realm balance: 100000000
// alice staked: true
// alice referrer is bob: true
// realm balance: 110000000
// alice day 0 chain pick: 0
// alice day 0 outcome: 1
// alice day 0 points: 30
// alice day 0 tickets: 1
// alice day 0 streak: 0
// bob points after RPS: 3
// alice day 0 check-in points: 140
// alice day 0 check-in streak: 1
// alice spin credits: 1
// bob points after check-in: 14
// alice spin prize: 10000000
// alice spin credits after spin: 0
// alice last spin prize: 10000000
// pot after spin: 90000000
// alice balance after spin: 110000000
// alice paid spin prize: 0
// alice spin credits after paid spin: 0
// alice tickets after paid spin: 1
// pot after paid spin: 95000000
// alice balance after paid spin: 110000000
// alice day 1 chain pick: 1
// alice day 1 outcome: 1
// alice day 1 streak: 2
// alice day 1 points: 290
// alice day 1 tickets: 2
// bob points day 1: 29
// bob day 1 chain pick: 1
// bob day 1 outcome: -1
// bob day 1 points: 139
// bob day 1 tickets: 0
// season tickets: 2
// alice staked after unstake: false
// alice balance after unstake: 120000000
// alice staked again: true
// alice referrer still bob: true
// season ended: true
// winners: 1
// winner share: 95000000
// alice balance after end: 215000000
// bob balance after end: 100000000
// realm balance after end: 10000000
