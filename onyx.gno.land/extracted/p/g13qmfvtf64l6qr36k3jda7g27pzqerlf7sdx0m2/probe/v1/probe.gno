package probe

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Hold moves the coins sent with the call into a sub-address of rlm.
func Hold(_ int, rlm realm, id string) address {
	sent := unsafe.OriginSend()
	sub := rlm.Sub("task/" + id)
	banker.NewBanker(banker.BankerTypeRealmSend, rlm).SendCoins(rlm.Address(), sub.Address(), chain.Coins(sent))
	return sub.Address()
}
