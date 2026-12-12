package probe1

import (
	"chain"
	"chain/banker"
)

// Hold moves amount ugnot from the realm into its sub-address "task/<id>".
func Hold(cur realm, id string, amount int64) address {
	sub := cur.Sub("task/" + id)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), sub.Address(), chain.Coins{{"ugnot", amount}})
	return sub.Address()
}

// Release sends the sub-address's coins to to.
func Release(cur realm, id string, to address, amount int64) {
	sub := cur.Sub("task/" + id)
	banker.NewBanker(banker.BankerTypeRealmSend, sub).SendCoins(sub.Address(), to, chain.Coins{{"ugnot", amount}})
}
