// Package mprobea is a throwaway probe: a realm that can send coins.
package mprobea

import (
	"chain"
	"chain/banker"
)

var paid int64

func Pay(cur realm, to address) {
	paid++
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", 1)})
}

func Render(path string) string { return "probe a" }
