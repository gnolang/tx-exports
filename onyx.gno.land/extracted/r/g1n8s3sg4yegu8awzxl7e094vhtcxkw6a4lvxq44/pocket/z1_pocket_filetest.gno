// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/pocket"
)

var (
	parent  = testutils.TestAddress("parent")
	botA    = testutils.TestAddress("botA")
	botB    = testutils.TestAddress("botB")
	shop    = testutils.TestAddress("shop")
	other   = testutils.TestAddress("other")
	realmP  = chain.PackageAddress("gno.land/r/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/pocket")
	t0      = int64(1_764_158_400)
)

func at(t int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(t, 0)
	ctx.OriginSend = nil
	testing.SetContext(ctx)
}

func send(amount int64) {
	coins := chain.Coins{{"ugnot", amount}}
	testing.IssueCoins(realmP, coins)
	testing.SetOriginSend(coins)
}

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func main(cur realm) {
	at(t0)
	testing.SetRealm(testing.NewUserRealm(parent))
	send(500)
	a := pocket.Give(cross(cur), botA, 100, 250)
	testing.SetRealm(testing.NewUserRealm(parent))
	send(500)
	b := pocket.Give(cross(cur), botB, 50, 60)
	testing.SetRealm(testing.NewUserRealm(parent))
	pocket.AddShop(cross(cur), "shop", shop)

	testing.SetRealm(testing.NewUserRealm(botA))
	println(pocket.Spend(cross(cur), a, shop, 40)) // the shop is new: ask
	at(t0 + 3601)
	testing.SetRealm(testing.NewUserRealm(botA))
	println(pocket.Spend(cross(cur), a, shop, 40))
	println(pocket.Spend(cross(cur), a, shop, 150)) // over its per-payment limit
	println(pocket.Spend(cross(cur), a, other, 10)) // not one of the parent's shops
	testing.SetRealm(testing.NewUserRealm(botB))
	println(pocket.Spend(cross(cur), b, shop, 50))
	println(pocket.Spend(cross(cur), b, shop, 20)) // bot B's own daily limit (60), bot A is not affected
	testing.SetRealm(testing.NewUserRealm(botA))
	println(pocket.Spend(cross(cur), a, shop, 90))
	println("shop", bal(shop), "left a", pocket.Left(a), "left b", pocket.Left(b))
	testing.SetRealm(testing.NewUserRealm(parent))
	pocket.Stop(cross(cur), a)
	testing.SetRealm(testing.NewUserRealm(botA))
	println(pocket.Spend(cross(cur), a, shop, 1))
	testing.SetRealm(testing.NewUserRealm(botA))
	pocket.Spend(cross(cur), b, shop, 1) // bot A can't spend bot B's allowance
}

// Output:
// ask the owner: payee-hold
// paid
// ask the owner: over-per-payment
// refused: unknown-payee
// paid
// ask the owner: over-daily-cap
// paid
// shop 180 left a 120 left b 10
// refused: frozen

// Error:
// only this allowance's spender can spend it
