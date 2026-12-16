package continuum

import (
	"chain"
	"chain/banker"
	"errors"
	"strconv"

	"gno.land/p/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/walras"
)

var (
	ErrFlashCallbackNil    = errors.New("continuum: flash callback is nil")
	ErrFlashNotRepaid      = errors.New("continuum: flash loan + fee not repaid to vault sub-realm")
	ErrFlashRequiresNative = errors.New("continuum: flash requires native ugnot market")
)

func Flash(cur realm, vaultID uint64, borrowQuote int64, callback func()) int64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	borrower := mustCaller(0, cur)
	if borrowQuote <= 0 {
		panic(ErrInvalidAmount)
	}
	if callback == nil {
		panic(ErrFlashCallbackNil)
	}
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	m := markets[v.MarketID]
	if m.QuoteToken != nil {
		panic("continuum: flash requires native ugnot market")
	}
	if !v.Active {
		panic(ErrVaultInactive)
	}
	if borrowQuote > v.QuoteBal {
		panic(ErrInsufficientBal)
	}

	fee, ok2 := walras.MulDivUp(borrowQuote, DefaultFlashFeeBps, walras.BpsScale)
	if !ok2 || fee < 1 {
		fee = 1
	}

	sub := vaultSubRealm(0, cur, v.ID)
	ro := banker.NewReadonlyBanker()
	balBefore := ro.GetCoin(v.SubAddr, "ugnot")

	flashLocked = true
	defer func() { flashLocked = false }()

	sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	sb.SendCoins(v.SubAddr, borrower, chain.Coins{{Denom: "ugnot", Amount: borrowQuote}})

	callback()

	balAfter := ro.GetCoin(v.SubAddr, "ugnot")
	if balAfter < balBefore+fee {
		panic(ErrFlashNotRepaid)
	}

	actualGain := balAfter - balBefore
	v.QuoteBal += actualGain

	chain.Emit("FlashCleared",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"borrower", borrower.String(),
		"borrowed", strconv.FormatInt(borrowQuote, 10),
		"fee_earned", strconv.FormatInt(actualGain, 10),
	)
	return actualGain
}
