// Package forward: alat dev Dungnome untuk meneruskan GNOT testnet dari key
// agent ke alamat mana pun (gnomcp hanya bisa kirim antar key agent).
// Koin yang dilampirkan pada tx (OriginSend) langsung diteruskan ke `to`.
package forward

import (
	"chain/banker"
	"chain/runtime/unsafe"
)

func Forward(cur realm, to address) {
	if !cur.Previous().IsUserCall() {
		panic("forward: direct user call only")
	}
	if !to.IsValid() {
		panic("forward: invalid address")
	}
	coins := unsafe.OriginSend()
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), to, coins)
}
