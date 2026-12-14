package parley

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// takeExact checks that this call came straight from a user and carried
// exactly want ugnot and nothing else, then books it as held. direct must be
// cur.Previous().IsUserCall() of the calling entry point.
//
// The two checks are a pair. OriginSend is what was attached to the
// transaction, which equals what this realm received only when the call
// comes directly from a user. If another realm or a script sat in between,
// it could keep the coins and still show the same OriginSend.
func takeExact(direct bool, want int64) {
	checkExact(direct, want)
	held += want
}

// checkExact is the checking half of takeExact. It changes nothing.
func checkExact(direct bool, want int64) {
	if !direct {
		panic("coins must be sent in a direct call from a user")
	}
	if want <= 0 {
		panic("amount must be positive")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != want {
		panic("send exactly " + itoa(want) + denom)
	}
}

// refuseCoins panics if coins were attached to a call that takes none.
// Without it they would sit in this realm with no owner.
func refuseCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins")
	}
}

// Withdraw pays the caller everything this realm owes them.
func Withdraw(cur realm) int64 {
	enter()
	refuseCoins()
	who := cur.Previous().Address()
	amount := creditOf(who)
	if amount <= 0 {
		panic("nothing to withdraw")
	}
	// Books first, then the coins.
	credits.Remove(who.String())
	owed -= amount
	if owed < 0 {
		panic("books out of balance")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, who, chain.Coins{{Denom: denom, Amount: amount}})
	chain.Emit("Withdrawn", "to", who.String(), "amount", itoa(amount))
	return amount
}
