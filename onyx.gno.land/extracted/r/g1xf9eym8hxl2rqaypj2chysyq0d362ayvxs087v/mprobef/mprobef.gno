// Package mprobef is a throwaway probe: coins and the drawing library.
package mprobef

import (
	"chain"
	"chain/banker"

	kit "gno.land/p/g1xf9eym8hxl2rqaypj2chysyq0d362ayvxs087v/michikit/v1"
)

var seen int

func Pay(cur realm, to address) {
	seen++
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", 1)})
}

func Render(path string) string { return kit.DrawCat(uint64(seen), false) }
