package bankeronly

import (
	"chain/banker"
	"chain/runtime/unsafe"
)

var merchant = unsafe.OriginCaller()

func Pay(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("direct call required")
	}
	payment := unsafe.OriginSend()
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(cur.Address(), merchant, payment)
}
