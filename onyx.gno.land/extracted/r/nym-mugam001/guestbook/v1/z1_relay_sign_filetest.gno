// Does not cover a relayed call without coins (guestbook_test.gno); it shows a real relay realm holding 1 GNOT cannot record it as a tip.

// PKGPATH: gno.land/r/test/relay
// SEND: 1000000ugnot
package relay

import (
	"chain/banker"

	"gno.land/r/nym-mugam001/guestbook/v1"
)

func main(cur realm) {
	println(banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot"))
	guestbook.Sign(cross(cur), "a tip I am keeping")
}

// Output:
// 1000000

// Error:
// guestbook: a call through another realm cannot carry coins
