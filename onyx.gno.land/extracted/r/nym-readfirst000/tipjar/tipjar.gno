// Package tipjar is a small tip jar, reviewed through Readfirst on Onyx: a community
// realm that takes coins, so gnoweb shows its "Read the code" notice.
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

var (
	owner address
	total int64
)

func init(cur realm) { owner = cur.Previous().Address() }

// Tip sends ugnot to the jar.
func Tip(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("tips come from users")
	}
	total += unsafe.OriginSend().AmountOf("ugnot")
}

// Withdraw sends the jar to its owner.
func Withdraw(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	amount := b.GetCoin(cur.Address(), "ugnot")
	b.SendCoins(cur.Address(), owner, chain.Coins{{"ugnot", amount}})
}

func Render(string) string {
	return "# Tip jar\n\n" + strconv.FormatInt(total, 10) + " ugnot tipped so far.\n"
}
