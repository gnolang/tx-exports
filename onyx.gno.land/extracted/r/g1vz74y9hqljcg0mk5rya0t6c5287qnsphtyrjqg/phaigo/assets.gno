package phaigo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/r/nt/grc20reg/v0"
)

// receiveNative returns the ugnot attached to this call.
//
// unsafe.OriginSend() only describes coins that reached this realm when the
// caller is the signing account itself (maketx call). A realm or a maketx-run
// script in between could have kept the envelope, so any other caller is
// refused; realms fund drops with a GRC20 such as wugnot instead.
func receiveNative(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("native deposits must come from a direct user call; realms should use a GRC20 token (e.g. wugnot)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != NativeDenom || sent[0].Amount <= 0 {
		panic("attach a positive ugnot amount and no other coins")
	}
	return sent[0].Amount
}

// rejectCoins refuses coins attached to calls that do not take deposits, so
// they cannot end up stranded in the realm.
func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept coins")
	}
}

// receiveGRC20 pulls amount of tokenKey from the caller using the allowance
// the caller granted this realm, and checks the realm's balance grew by
// exactly amount.
func receiveGRC20(cur realm, tokenKey string, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	tok := grc20reg.Get(tokenKey)
	if tok == nil {
		panic("token not registered in grc20reg: " + tokenKey)
	}
	self := cur.Address()
	caller := cur.Previous().Address()
	before := tok.BalanceOf(self)
	if err := tok.RealmTeller(0, cur).TransferFrom(0, cur, caller, self, amount); err != nil {
		panic(err)
	}
	if tok.BalanceOf(self)-before != amount {
		panic("token balance did not increase by the deposited amount")
	}
}

// pay sends amount of asset from the realm to `to`. Callers update their own
// state before calling it.
func pay(cur realm, a Asset, to address, amount int64) {
	if amount <= 0 {
		return
	}
	if a.Kind == AssetNative {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(NativeDenom, amount)))
		return
	}
	tok := grc20reg.MustGet(a.TokenKey)
	if err := tok.RealmTeller(0, cur).Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

// transferGRC20From moves tokens straight from the caller to `to` using the
// caller's allowance to this realm; nothing is held by the realm.
func transferGRC20From(cur realm, tokenKey string, to address, amount int64) {
	tok := grc20reg.Get(tokenKey)
	if tok == nil {
		panic("token not registered in grc20reg: " + tokenKey)
	}
	if err := tok.RealmTeller(0, cur).TransferFrom(0, cur, cur.Previous().Address(), to, amount); err != nil {
		panic(err)
	}
}

func nativeAsset() Asset { return Asset{Kind: AssetNative} }

func grc20Asset(tokenKey string) Asset {
	if tokenKey == "" {
		panic("empty token key")
	}
	return Asset{Kind: AssetGRC20, TokenKey: tokenKey}
}

func heldNative(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, NativeDenom)
}
