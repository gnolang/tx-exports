package hocku_credit_demo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Owner commands take their identity from the immediate, direct caller.
// Never use transaction origin to authenticate a forwarded call.
func directOwner(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() == "" {
		panic("unauthorized")
	}
	return caller.Address()
}

// The public payable entry point also calls runtime.AssertOriginCall directly.
// The envelope must never be treated as a receipt on a forwarded call.
func requirePayment(cur realm, expected int64) {
	directOwner(cur)
	requireExactNative(unsafe.OriginSend(), expected)
}

func requireNoAttachedFunds() {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected_attached_funds")
	}
}

// requireAttachedNative accepts exactly one positive native coin and returns
// its amount. Payable entry points use it for operator capital, never for a
// caller-supplied payout amount.
func requireAttachedNative() int64 {
	coins := unsafe.OriginSend()
	if len(coins) != 1 {
		panic("invalid_coin_count")
	}
	if coins[0].Denom != nativeDenom {
		panic("wrong_denomination")
	}
	return positiveAmount(coins[0].Amount)
}

func nativeCash(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), nativeDenom)
}

func sendNative(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to,
		chain.Coins{{Denom: nativeDenom, Amount: positiveAmount(amount)}})
}
