// Package vault is a spike: can a realm take in coins, hold them, and pay
// them back out?
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
)

var (
	self     address
	balances avl.Tree // address -> int64 (ugnot)
	total    int64
)

func init(cur realm) {
	self = cur.Address()
}

func balanceOf(key string) int64 {
	v := balances.Get(key)
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Deposit credits the caller with the ugnot attached to this call.
//
// The caller check and the amount check are a pair: OriginSend only equals
// what this realm received when the call comes straight from a user.
func Deposit(cur realm) int64 {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("deposit must come straight from a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("send ugnot only")
	}
	amount := sent[0].Amount
	if amount <= 0 {
		panic("nothing sent")
	}
	key := caller.Address().String()
	balances.Set(key, balanceOf(key)+amount)
	total += amount
	return balanceOf(key)
}

// Withdraw pays the caller back up to what they deposited.
func Withdraw(cur realm, amount int64) int64 {
	caller := cur.Previous()
	key := caller.Address().String()
	bal := balanceOf(key)
	if amount <= 0 || amount > bal {
		panic("amount is more than your balance")
	}
	// Update the books first, then move the coins.
	balances.Set(key, bal-amount)
	total -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(self, caller.Address(), chain.Coins{{"ugnot", amount}})
	return balanceOf(key)
}

// Booked is what the realm's own records say it owes.
func Booked() int64 { return total }

// Held is what the realm's address really holds.
func Held() int64 { return banker.NewReadonlyBanker().GetCoin(self, "ugnot") }

func BalanceOf(addr address) int64 { return balanceOf(addr.String()) }

func Render(_ string) string { return "vault spike" }
