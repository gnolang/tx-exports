// Package tavernsavings is an honest demo vault integrated with Backstop:
// deposit GNOT, withdraw your own balance any time.
package tavernsavings

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	backstop "gno.land/r/nym-backstop001/backstop/v2"
)

var (
	balances = avl.NewTree() // address.String() -> int64
	total    int64
	self     string
)

func init(cur realm) {
	self = cur.PkgPath()
	backstop.Register(cross(cur), "Tavern Savings", "demo")
}

// Deposit credits the GNOT sent with this call to the caller.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	who := unsafe.OriginCaller() // same identity Backstop credits; AssertOriginCall makes it the signer
	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt <= 0 {
		panic("send some ugnot to deposit")
	}
	balances.Set(who.String(), BalanceOf(who)+amt)
	total += amt
	backstop.OnDeposit(cross(cur), amt)
}

// Withdraw sends amt of the caller's own balance back to them.
func Withdraw(cur realm, amt int64) {
	runtime.AssertOriginCall()
	who := unsafe.OriginCaller() // same identity Backstop credits; AssertOriginCall makes it the signer
	bal := BalanceOf(who)
	if amt <= 0 || amt > bal {
		panic("insufficient balance")
	}
	balances.Set(who.String(), bal-amt)
	total -= amt
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.Coins{{"ugnot", amt}})
	backstop.OnWithdraw(cross(cur), amt)
}

func BalanceOf(who address) int64 {
	v := balances.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func Total() int64 { return total }

func Render(_ string) string {
	return "# Tavern Savings\n\nSave GNOT with friends, withdraw any time.\n\n" +
		backstop.Badge(self) + "\n\nTotal saved: " + strconv.FormatInt(total, 10) + " ugnot\n"
}
