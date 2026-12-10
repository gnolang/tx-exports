package lastcall

import (
	"chain"
	"chain/banker"
)

// vaultBalance is the ugnot held by the realm.
func vaultBalance() int64 {
	return banker.NewReadonlyBanker().GetCoins(vaultAddr).AmountOf(denom)
}

// assertSolvent enforces invariant I1: the vault can always pay every open
// position its max payout and every settled position what it is owed.
func assertSolvent() {
	if vaultBalance() < totalReserved {
		panic("the house is full, try a smaller size")
	}
}

// pay sends ugnot from the vault with a banker the crossing function created.
// Every payment goes through here, after all state changes are done.
func pay(b banker.Banker, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b.SendCoins(vaultAddr, to, chain.Coins{{denom, amount}})
}
