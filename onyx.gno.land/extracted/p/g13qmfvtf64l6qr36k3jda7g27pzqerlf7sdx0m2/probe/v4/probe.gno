package probe

import (
	"chain"
	"chain/banker"
)

// Pay sends amount ugnot from rlm to to.
func Pay(_ int, rlm realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, rlm).SendCoins(rlm.Address(), to, chain.Coins{{"ugnot", amount}})
}
