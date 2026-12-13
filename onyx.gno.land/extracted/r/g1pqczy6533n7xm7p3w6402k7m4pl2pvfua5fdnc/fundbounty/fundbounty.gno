package fundbounty

import (
	"chain"
	"chain/banker"
)

// Fund accepts coins on this call and forwards them to the Tinker bounty realm.
func Fund(cur realm) {
	sent := chain.OriginSend()
	if sent.AmountOf("ugnot") < 1 {
		panic("send ugnot")
	}
	to := address("g13dkf78ef440t8vnft2hdkr42qme67c62wmf609")
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, sent)
}
