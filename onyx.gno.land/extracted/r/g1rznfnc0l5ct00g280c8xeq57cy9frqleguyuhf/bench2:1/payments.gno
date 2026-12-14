package bench

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// requireExactUgnot asserts that the transaction attached exactly want ugnot
// and nothing else. Callers must already be gated on
// cur.Previous().IsUserCall(): OriginSend describes the transaction envelope,
// not what this realm actually received.
func requireExactUgnot(want int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic(ErrInvalidPayment)
	}
	if sent[0].Denom != UgnotDenom || sent[0].Amount != want {
		panic(ErrInvalidPayment)
	}
}

// sendUgnot sends amount ugnot from the current realm to to. State must be
// updated before calling this (checks-effects-interactions). The dummy first
// parameter keeps this helper non-crossing.
func sendUgnot(_ int, rlm realm, to address, amount int64) {
	if amount <= 0 {
		panic(ErrInvalidAmount)
	}
	if to == rlm.Address() {
		// Sending to self is a no-op but would still be a bug in the caller.
		panic(ErrInvalidAmount)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.Coins{{Denom: UgnotDenom, Amount: amount}})
}
