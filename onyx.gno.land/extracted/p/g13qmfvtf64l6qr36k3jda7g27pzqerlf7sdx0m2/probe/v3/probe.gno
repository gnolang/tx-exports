package probe

import (
	"chain"
	"chain/banker"
)

// Hold moves amount ugnot from rlm into its sub-address "task/<id>".
func Hold(_ int, rlm realm, id string, amount int64) address {
	sub := rlm.Sub("task/" + id)
	banker.NewBanker(banker.BankerTypeRealmSend, rlm).SendCoins(rlm.Address(), sub.Address(), chain.Coins{{"ugnot", amount}})
	return sub.Address()
}
