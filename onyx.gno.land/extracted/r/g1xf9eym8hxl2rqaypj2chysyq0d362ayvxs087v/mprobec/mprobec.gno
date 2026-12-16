// Package mprobec is a throwaway probe: coins, origin send and the deployer.
package mprobec

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

var (
	admin address
	pot   int64
)

func init(cur realm) { admin = unsafe.OriginCaller() }

func payment(user bool) int64 {
	if !user {
		panic("payments must come directly from a wallet")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" {
		panic("send only ugnot")
	}
	return coins[0].Amount
}

func Put(cur realm) { pot += payment(cur.Previous().IsUserCall()) }

func Take(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the house")
	}
	amount := pot
	pot = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), admin, chain.Coins{chain.NewCoin("ugnot", amount)})
}

func Render(path string) string { return "probe c" }
