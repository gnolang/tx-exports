package leash

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// realmBalance is the realm's real ugnot balance at the bank.
func realmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(selfAddr, Denom)
}

// assertNoCoins: functions that are not deposits must not receive coins,
// otherwise coins enter the realm without a ledger credit (ledger drift).
func assertNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
}

// depositAmount parses the tx deposit: exactly one coin, denom ugnot, amount > 0.
// Deposit paths pair this with runtime.AssertOriginCall() and an IsUserCall()
// caller check (env-notes §5.1, approved decision).
func depositAmount() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic(ErrBadDeposit)
	}
	return sent[0].Amount
}

// assertSolvent is the write-time invariant: the ledger may never claim more than the bank holds.
// This also neutralizes double-credit: if one tx (e.g. MsgRun) calls Create twice, both calls see
// the same OriginSend, and the second credit fails this check.
func assertSolvent() {
	if totalLocked > realmBalance() {
		panic(ErrInsolvent)
	}
}

// pay sends ugnot from the realm. Callers MUST update state before calling pay.
// NewBanker needs the live `cur` on v1.8.1-rc.1 (env-notes §2.2).
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: Denom, Amount: amount}})
}
