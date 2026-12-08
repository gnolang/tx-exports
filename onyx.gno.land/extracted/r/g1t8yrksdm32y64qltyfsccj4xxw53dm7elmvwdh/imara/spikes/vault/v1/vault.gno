package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

var (
	balances avl.Tree
	total int64
	vaultAddress address
)

func init(cur realm) { vaultAddress = cur.Address() }

func Deposit(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic(ErrBadSend)
	}
	amount := sent[0].Amount
	if amount > (1<<63-1)-total {
		panic(ErrMath)
	}
	caller := cur.Previous().Address()
	balances.Set(string(caller), BalanceOf(caller)+amount)
	total += amount
	chain.Emit("spike_deposit", "caller", string(caller), "amount", strconv.FormatInt(amount, 10))
}

func Withdraw(cur realm) {
	caller := cur.Previous().Address()
	amount := BalanceOf(caller)
	if amount == 0 {
		panic(ErrAmountZero)
	}
	balances.Remove(string(caller))
	total -= amount
	chain.Emit("spike_withdraw", "caller", string(caller), "amount", strconv.FormatInt(amount, 10))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func BalanceOf(who address) int64 {
	v := balances.Get(string(who))
	if v == nil { return 0 }
	return v.(int64)
}

func Total() int64 { return total }

func BankBalance() int64 { return banker.NewReadonlyBanker().GetCoin(vaultAddress, "ugnot") }

func Render(path string) string {
	return "# Imara custody spike\n\nAccounted ugnot: " + strconv.FormatInt(total, 10) + "\nBank ugnot: " + strconv.FormatInt(BankBalance(), 10)
}
