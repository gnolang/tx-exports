package imprest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// takeExact checks the ugnot attached to this call. It reads the observed
// send, never the realm's balance, so stray coins sent to the realm cannot
// stand in for a payment. Callers have already checked IsUserCall, which is
// what guarantees the attached coins really landed here.
func takeExact(amount int64) {
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") != amount || len(sent) != 1 {
		panic(ErrSendMismatch)
	}
}

// forward pays the supplier at once and checks that exactly the amount left.
// The realm never keeps the money.
func forward(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	before := bk.GetCoin(cur.Address(), "ugnot")
	bk.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
	after := bk.GetCoin(cur.Address(), "ugnot")
	if before-after != amount {
		panic(ErrPayoutMismatch)
	}
}
