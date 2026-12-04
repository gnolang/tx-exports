package continuum

import (
	"chain"
	"chain/banker"
	"errors"
	"strconv"

	"gno.land/p/nym-continuum418/walras"
)

var (
	ErrFlashCallbackNil    = errors.New("continuum: flash callback is nil")
	ErrFlashNotRepaid      = errors.New("continuum: flash loan + fee not repaid to vault sub-realm")
	ErrFlashRequiresNative = errors.New("continuum: flash requires native ugnot market")
)

// Flash provides contractless lexical-closure flash liquidity directly from an isolated
// vault sub-realm (#v/<id>). Designed for ephemeral MsgRun scripts and cross-realm arbitrageurs.
//
// The borrower receives borrowQuote ugnot at cur.Previous().Address(), executes callback(),
// and must transfer at least (borrowQuote + fee) ugnot back to vault.SubAddr before returning.
// Fee (5 bps, min 1 ugnot) accrues 100% to the LP vault.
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

	// Lend directly from the vault's isolated sub-realm bank account.
	sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	sb.SendCoins(v.SubAddr, borrower, chain.Coins{{Denom: "ugnot", Amount: borrowQuote}})

	// Execute caller's lexical closure (MsgRun or external realm).
	callback()

	// Strict post-closure solvency check: vault sub-realm balance must be >= balBefore + fee.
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
