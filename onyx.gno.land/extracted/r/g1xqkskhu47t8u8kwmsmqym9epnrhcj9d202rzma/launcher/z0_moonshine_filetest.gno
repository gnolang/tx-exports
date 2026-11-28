// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/moonshine/launcher"
)

var (
	creator     = testutils.TestAddress("creator")
	buyer       = testutils.TestAddress("buyer")
	factoryAddr = chain.PackageAddress("gno.land/r/moonshine/launcher")
	wugnotAddr  = chain.PackageAddress("gno.land/r/gnoland/wugnot")
)

func main(cur realm) {
	testing.SetOriginCaller(creator)
	id := launcher.Create(cross(cur), "Moon", "MOON", "first brew", "")
	fmt.Println("token:", id)
	fmt.Println("opening price:", launcher.Price(id))

	testing.IssueCoins(buyer, chain.Coins{{"ugnot", 1000000}})
	coins := chain.Coins{{"ugnot", 1000000}}
	testing.SetOriginCaller(buyer)
	testing.SetOriginSend(coins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(buyer, wugnotAddr, coins)
	wugnot.Deposit(cross(cur))
	fmt.Println("buyer wugnot:", wugnot.BalanceOf(buyer))

	testing.SetOriginCaller(buyer)
	wugnot.Approve(cross(cur), factoryAddr, 1000000)

	testing.SetOriginCaller(buyer)
	out := launcher.Buy(cross(cur), id, 10000)
	fmt.Println("bought:", out)
	fmt.Println("price after buy:", launcher.Price(id))
	fmt.Println("creator wugnot:", wugnot.BalanceOf(creator))
	fmt.Println("factory wugnot:", wugnot.BalanceOf(factoryAddr))

	testing.SetOriginCaller(buyer)
	payout := launcher.Sell(cross(cur), id, out/2)
	fmt.Println("sold payout:", payout)
	fmt.Println("buyer wugnot:", wugnot.BalanceOf(buyer))
	fmt.Println("price after sell:", launcher.Price(id))

	testing.SetOriginCaller(buyer)
	out2 := launcher.Buy(cross(cur), id, 100000)
	sold, reserve, _ := launcher.CurveState(id)
	fmt.Println("second buy:", out2)
	fmt.Println("sold:", sold)
	fmt.Println("reserve:", reserve)

	testing.SetOriginCaller(creator)
	launcher.Graduate(cross(cur), id)
	escTokens, escWugnot := launcher.GraduationEscrow(id)
	fmt.Println("escrow tokens:", escTokens)
	fmt.Println("escrow wugnot:", escWugnot)
	fmt.Println("graduated:", launcher.GetToken(id).Graduated)
}

// Output:
// token: gno.land/r/moonshine/launcher.MOON.0000001
// opening price: 37500000
// buyer wugnot: 1000000
// bought: 261247
// price after buy: 37524503
// creator wugnot: 100
// factory wugnot: 9900
// sold payout: 4900
// buyer wugnot: 994900
// price after sell: 37512250
// second buy: 2603974
// sold: 2734598
// reserve: 102900
// escrow tokens: 200000000
// escrow wugnot: 102900
// graduated: true
