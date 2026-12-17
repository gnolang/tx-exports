package cairnlight

import (
	"chain"
	"chain/banker"
)

// Stakes are paid back by pull: a settled verdict only adds to the winner's
// claimable balance, and the winner takes it with Withdraw. Nothing in the
// verdict path sends coins, so a failing recipient cannot block a verdict.

func credit(a address, amount int64) {
	if amount <= 0 {
		return
	}
	claimable.Set(a.String(), claimableOf(a)+amount)
}

func claimableOf(a address) int64 {
	v := claimable.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Claimable is what an address may withdraw now, in ugnot.
func Claimable(a address) int64 { return claimableOf(a) }

// Withdraw sends the caller everything they can claim. The balance is zeroed
// before the coins move.
func Withdraw(cur realm) int64 {
	caller := cur.Previous().Address()
	amount := takeClaimable(caller)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
	chain.Emit("Withdrawn", "to", caller.String(), "ugnot", i64(amount))
	return amount
}

func takeClaimable(caller address) int64 {
	amount := claimableOf(caller)
	if amount <= 0 {
		panic(fail("nothing to withdraw"))
	}
	claimable.Set(caller.String(), int64(0))
	held -= amount
	return amount
}

// Reputation counts confirmed attestations and accepted answers, minus slashed
// attestations. It is informational: nothing on-chain gates on it yet.
func Reputation(a address) int {
	v := reputation.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

func addRep(a address, delta int) {
	reputation.Set(a.String(), Reputation(a)+delta)
}
