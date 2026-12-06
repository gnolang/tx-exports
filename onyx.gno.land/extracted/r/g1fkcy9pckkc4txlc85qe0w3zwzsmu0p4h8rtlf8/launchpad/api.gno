package launchpad

import (
	"gno.land/p/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/curve"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// CreateToken launches a token. Attach at least 1 GNOT (1000000ugnot), which
// is the creation fee. Anything above it is spent as the creator's first buy
// on the new curve, subject to the early buy limit of about 0.15 GNOT. The
// creator earns the trading fee on every curve trade. Returns the token's
// grc20reg key.
//
// symbol must be 2 to 10 capital letters or digits. name is up to 32 letters,
// digits, spaces and . _ - . description is up to 280 printable ASCII
// characters.
func CreateToken(cur realm, name, symbol, description string) string {
	creator := cur.Previous().Address()
	paid := depositNative(cur.Previous().IsUserCall())
	if paid < uint64(creationFee) {
		panic("launchpad: attach at least 1 GNOT (1000000ugnot) to launch a token")
	}
	validateName(name)
	validateSymbol(symbol)
	validateDescription(description)
	if bySymbol.Has(symbol) {
		panic("launchpad: that symbol is already taken")
	}

	c, err := curve.NewCurve(params)
	must(err)
	self := cur.Address()

	token, ledger := grc20.NewToken(name, symbol, decimals, nextTokenID.Next(), cur)
	must(ledger.Mint(self, toInt(params.TotalSupply())))
	key := grc20reg.Register(cross(cur), token, symbol)

	idSeq++
	rec := &tokenRec{
		id:          idSeq,
		symbol:      symbol,
		name:        name,
		description: description,
		creator:     creator,
		createdAt:   now(),
		key:         key,
		token:       token,
		ledger:      ledger,
		phase:       phaseCurve,
		curve:       c,
		early:       avl.NewTree(),
	}
	byID.Set(idKey(rec.id), rec)
	bySymbol.Set(symbol, rec)
	protocolFees += uint64(creationFee)

	emit("TokenCreated", "symbol", symbol, "name", name, "creator", creator.String(), "key", key)

	if extra := paid - uint64(creationFee); extra > 0 {
		buyCurve(0, cur, rec, creator, extra, 0)
	}
	return key
}

// Buy spends the GNOT attached to the call on token symbol and returns the
// token units received (6 decimals). minTokensOut protects against price
// moves, the call fails if fewer tokens would be received. If the buy reaches
// the end of the curve it fills what is left, refunds the rest and graduates
// the token to its pool in the same transaction.
func Buy(cur realm, symbol string, minTokensOut int64) int64 {
	rec := mustToken(symbol)
	buyer := cur.Previous().Address()
	gross := depositNative(cur.Previous().IsUserCall())
	if minTokensOut < 0 {
		panic("launchpad: minimum must not be negative")
	}
	if rec.phase == phaseAMM {
		return toInt(buyPool(0, cur, rec, buyer, gross, uint64(minTokensOut)))
	}
	return toInt(buyCurve(0, cur, rec, buyer, gross, uint64(minTokensOut)))
}

// Sell sells tokensIn token units from the caller's balance back to the curve
// or the pool and returns the GNOT paid, in ugnot. The caller needs no
// approval, the call moves the tokens itself. minQuoteOut protects against
// price moves.
func Sell(cur realm, symbol string, tokensIn, minQuoteOut int64) int64 {
	rec := mustToken(symbol)
	seller := cur.Previous().Address()
	if tokensIn <= 0 {
		panic("launchpad: amount must be positive")
	}
	if minQuoteOut < 0 {
		panic("launchpad: minimum must not be negative")
	}
	if rec.phase == phaseAMM {
		return toInt(sellPool(0, cur, rec, seller, uint64(tokensIn), uint64(minQuoteOut)))
	}
	return toInt(sellCurve(0, cur, rec, seller, uint64(tokensIn), uint64(minQuoteOut)))
}

// ClaimCreatorFees pays the token's creator the curve trading fees earned so
// far. Only the creator can call it. Returns the ugnot paid.
func ClaimCreatorFees(cur realm, symbol string) int64 {
	rec := mustToken(symbol)
	by := cur.Previous().Address()
	if by != rec.creator {
		panic("launchpad: only the creator can claim these fees")
	}
	amount := rec.creatorFees
	if amount == 0 {
		panic("launchpad: no fees to claim")
	}
	rec.creatorFees = 0
	pay(0, cur, by, amount)
	emit("FeesClaimed", "symbol", symbol, "to", by.String(), "amount", u(amount))
	return toInt(amount)
}

// ClaimProtocolFees pays the treasury the creation fees collected so far. The
// treasury is the address that deployed this realm. It can claim nothing else.
func ClaimProtocolFees(cur realm) int64 {
	by := cur.Previous().Address()
	if by != treasury {
		panic("launchpad: only the treasury can claim creation fees")
	}
	amount := protocolFees
	if amount == 0 {
		panic("launchpad: no fees to claim")
	}
	protocolFees = 0
	pay(0, cur, by, amount)
	emit("ProtocolFeesClaimed", "to", by.String(), "amount", u(amount))
	return toInt(amount)
}
