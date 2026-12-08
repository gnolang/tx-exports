package oracle

import (
	"chain"
	"chain/banker"
)

// escrowed is how much of the realm's ugnot balance belongs to open
// requests (bonds plus rewards not yet paid out).
//
// It exists because on real Onyx, GetCoin on an OriginSend banker returns
// the realm's whole balance, not just this message's attached coins. A
// second joiner would otherwise be credited with the first joiner's bond
// too. balance - escrowed is each call's true deposit. This was found and
// fixed live in beacon v4 with two real wallets; oracle v3 keeps the same proven
// accounting.
var escrowed int64

// burned is slashed stake that was not paid to the reporter. It stays in
// the realm's balance forever, so it stays counted in escrowed.
var burned int64

// takeDeposit returns the ugnot attached to the current message and marks
// it as escrowed. The self-send of exactly that amount is what tells the
// chain the attached coins were observed (without it, real transactions
// fail with UnobservedSendError, which local tests do not catch).
func takeDeposit(cur realm) int64 {
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	balance := ob.GetCoin(cur.Address(), "ugnot")
	sent := balance - escrowed
	if sent <= 0 {
		return 0
	}
	ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", sent)})
	escrowed += sent
	return sent
}


// payOut sends escrowed ugnot to an address and releases it from escrow.
func payOut(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
	escrowed -= amount
}
