package mintmark

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

const nativeDenom = "ugnot"

func subVault(cur realm, symbol string) realm {
	return cur.Sub("s/" + symbol)
}

func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("realm handle is not current")
	}
}

func assertDirectEOA(cur realm) {
	assertCurrent(cur)
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by an EOA")
	}
}

// assertNoOriginSend rejects accidental coin attachments on non-payable calls
// so callers cannot strand ugnot or banknotes in the realm account.
func assertNoOriginSend() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept attached coins")
	}
}

// assertOriginUgnot validates that OriginSend contains only ugnot (no stray denoms)
// and returns the exact ugnot amount.
func assertOriginUgnot(allowZero bool) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		if allowZero {
			return 0
		}
		panic("ugnot payment required")
	}
	if len(sent) != 1 || sent[0].Denom != nativeDenom {
		panic("only ugnot may be attached to this call")
	}
	amt := sent[0].Amount
	if amt < 0 || (!allowZero && amt == 0) {
		panic("ugnot payment must be positive")
	}
	return amt
}

// assertOriginNote validates that OriginSend contains only the expected native
// banknote denom and returns the positive unit count.
func assertOriginNote(expectedDenom string) int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != expectedDenom {
		panic("must send exact series banknote denom: " + expectedDenom)
	}
	if sent[0].Amount <= 0 {
		panic("banknote amount must be positive")
	}
	return sent[0].Amount
}

// moveOriginUgnotToSub transfers the caller's ugnot deposit from the realm's
// origin-send envelope directly into the series' isolated sub-realm vault.
func moveOriginUgnotToSub(cur realm, subAddr address, amount int64) {
	if amount <= 0 {
		return
	}
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	ob.SendCoins(cur.Address(), subAddr, chain.NewCoins(chain.NewCoin(nativeDenom, amount)))
}

// issueNotes mints first-class native consensus coins under this realm's prefix.
func issueNotes(cur realm, to address, symbol string, units int64) {
	ib := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	ib.IssueCoin(to, denom, units)
}

// burnHeldNotes enforces the non-custodial burn-only invariant: coins are ONLY
// removed from cur.Address() after being explicitly transferred into this realm
// in the current transaction. No function ever burns from a holder's wallet.
func burnHeldNotes(cur realm, symbol string, units int64) {
	ib := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	ib.RemoveCoin(cur.Address(), denom, units)
}

// payFromSub disburses ugnot solely from the isolated sub-realm vault for symbol.
func payFromSub(cur realm, symbol string, to address, amount int64) {
	if amount <= 0 {
		return
	}
	sub := subVault(cur, symbol)
	sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	sb.SendCoins(sub.Address(), to, chain.NewCoins(chain.NewCoin(nativeDenom, amount)))
}
