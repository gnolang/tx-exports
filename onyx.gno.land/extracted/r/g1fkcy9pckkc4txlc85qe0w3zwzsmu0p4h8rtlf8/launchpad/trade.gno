package launchpad

import (
	"gno.land/p/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/curve"
)

// buyPlan is what a curve buy does with the gross amount sent.
type buyPlan struct {
	net    uint64 // goes to the curve, minus the fee
	tokens uint64
	used   uint64 // part of net the curve took, less than net only on the last fill
	fee    uint64 // goes to the creator
	refund uint64 // goes back to the buyer
}

// planCurveBuy works out a buy without changing anything. ok is false when the
// amount is below the minimum or too small to buy a single token unit. It does
// not apply the early buy limit, buyCurve does.
//
// gross = used + fee + refund always holds.
func planCurveBuy(rec *tokenRec, gross uint64) (buyPlan, bool) {
	if gross < minTrade || rec.phase != phaseCurve {
		return buyPlan{}, false
	}
	bps := rec.curve.Params().FeeBps
	fee0 := curve.FeeCeil(gross, bps)
	net := gross - fee0
	tokens, used := rec.curve.QuoteBuy(net)
	if tokens == 0 {
		return buyPlan{}, false
	}
	fee := fee0
	if used < net { // final fill, charge the fee on what was actually used
		fee = curve.FeeCeil(used, bps)
		if fee > fee0 {
			fee = fee0
		}
	}
	if used > net || used+fee > gross {
		return buyPlan{}, false
	}
	return buyPlan{net: net, tokens: tokens, used: used, fee: fee, refund: gross - used - fee}, true
}

// earlyLimit is the most one address can buy while a token is young.
func earlyLimit(rec *tokenRec) uint64 {
	v, _ := curve.MulDiv(rec.curve.Params().CurveTokens, earlyCapBps, curve.BpsDenominator)
	return v
}

func (r *tokenRec) noteTrade() {
	r.trades++
	if r.trades >= earlyTrades {
		r.early = nil
	}
}

// buyCurve executes a curve buy for buyer, who has already paid gross.
func buyCurve(_ int, rlm realm, rec *tokenRec, buyer address, gross, minOut uint64) uint64 {
	if gross < minTrade {
		panic("launchpad: a buy must be at least 0.01 GNOT")
	}
	pl, ok := planCurveBuy(rec, gross)
	if !ok {
		panic("launchpad: amount too small to buy any tokens")
	}
	if pl.tokens < minOut {
		panic("launchpad: slippage, you would receive fewer tokens than your minimum")
	}

	if rec.early != nil {
		var prev uint64
		if v := rec.early.Get(string(buyer)); v != nil {
			prev = v.(uint64)
		}
		if prev+pl.tokens > earlyLimit(rec) {
			panic("launchpad: early buy limit, one address can buy at most 2% of the curve during a token's first 20 trades")
		}
		rec.early.Set(string(buyer), prev+pl.tokens)
	}

	// Effects first, then the token and coin transfers.
	tokens, used := rec.curve.Buy(pl.net)
	if tokens != pl.tokens || used != pl.used {
		panic("launchpad: internal error, curve state changed during a buy")
	}
	rec.creatorFees += pl.fee
	rec.noteTrade()
	rec.addTrade(tradeRec{buy: true, who: buyer, tokens: tokens, quote: gross - pl.refund, at: now()})

	must(rec.ledger.Transfer(rlm.Address(), buyer, toInt(tokens)))
	pay(0, rlm, buyer, pl.refund)

	emit("Trade",
		"symbol", rec.symbol, "side", "buy", "who", buyer.String(),
		"tokens", u(tokens), "quote", u(gross-pl.refund), "fee", u(pl.fee), "phase", "CURVE")

	if rec.curve.Complete() {
		graduate(0, rlm, rec)
	}
	return tokens
}

// sellCurve executes a curve sell for seller.
func sellCurve(_ int, rlm realm, rec *tokenRec, seller address, tokensIn, minOut uint64) uint64 {
	gross, err := rec.curve.QuoteSell(tokensIn)
	must(err)
	fee := curve.FeeCeil(gross, rec.curve.Params().FeeBps)
	payout := gross - fee
	if payout == 0 {
		panic("launchpad: amount too small to sell")
	}
	if payout < minOut {
		panic("launchpad: slippage, you would receive less GNOT than your minimum")
	}

	_, err = rec.curve.Sell(tokensIn)
	must(err)
	rec.creatorFees += fee
	rec.noteTrade()
	rec.addTrade(tradeRec{buy: false, who: seller, tokens: tokensIn, quote: payout, at: now()})

	must(rec.ledger.Transfer(seller, rlm.Address(), toInt(tokensIn)))
	pay(0, rlm, seller, payout)

	emit("Trade",
		"symbol", rec.symbol, "side", "sell", "who", seller.String(),
		"tokens", u(tokensIn), "quote", u(payout), "fee", u(fee), "phase", "CURVE")
	return payout
}

// graduate moves a completed curve into its pool. The pool holds the raised
// GNOT and the reserved tokens, and there is no way to take them out.
func graduate(_ int, rlm realm, rec *tokenRec) {
	p := rec.curve.Params()
	pool, err := curve.NewPool(rec.curve.RealQuote(), p.ReservedTokens, p.PoolFeeBps)
	must(err)
	if rec.token.ReadonlyTeller().BalanceOf(rlm.Address()) < toInt(pool.Token()) {
		panic("launchpad: internal error, pool tokens are missing")
	}
	rec.pool = pool
	rec.phase = phaseAMM
	rec.graduatedAt = now()
	gradSeq++
	graduated.Set(idKey(gradSeq), rec)
	emit("Graduated", "symbol", rec.symbol, "quote", u(pool.Quote()), "tokens", u(pool.Token()))
}

// buyPool swaps gross GNOT for tokens in the pool. The fee stays in the pool.
func buyPool(_ int, rlm realm, rec *tokenRec, buyer address, gross, minOut uint64) uint64 {
	if gross < minTrade {
		panic("launchpad: a buy must be at least 0.01 GNOT")
	}
	tokens, err := rec.pool.QuoteBuy(gross)
	must(err)
	if tokens == 0 {
		panic("launchpad: amount too small to buy any tokens")
	}
	if tokens < minOut {
		panic("launchpad: slippage, you would receive fewer tokens than your minimum")
	}
	if got, err := rec.pool.Buy(gross); err != nil || got != tokens {
		panic("launchpad: internal error, pool state changed during a buy")
	}
	rec.addTrade(tradeRec{buy: true, who: buyer, tokens: tokens, quote: gross, at: now()})
	must(rec.ledger.Transfer(rlm.Address(), buyer, toInt(tokens)))
	emit("Trade",
		"symbol", rec.symbol, "side", "buy", "who", buyer.String(),
		"tokens", u(tokens), "quote", u(gross), "fee", "0", "phase", "GRADUATED")
	return tokens
}

// sellPool swaps tokens for GNOT in the pool.
func sellPool(_ int, rlm realm, rec *tokenRec, seller address, tokensIn, minOut uint64) uint64 {
	out, err := rec.pool.QuoteSell(tokensIn)
	must(err)
	if out == 0 {
		panic("launchpad: amount too small to sell")
	}
	if out < minOut {
		panic("launchpad: slippage, you would receive less GNOT than your minimum")
	}
	if got, err := rec.pool.Sell(tokensIn); err != nil || got != out {
		panic("launchpad: internal error, pool state changed during a sell")
	}
	rec.addTrade(tradeRec{buy: false, who: seller, tokens: tokensIn, quote: out, at: now()})
	must(rec.ledger.Transfer(seller, rlm.Address(), toInt(tokensIn)))
	pay(0, rlm, seller, out)
	emit("Trade",
		"symbol", rec.symbol, "side", "sell", "who", seller.String(),
		"tokens", u(tokensIn), "quote", u(out), "fee", "0", "phase", "GRADUATED")
	return out
}

func feeOf(rec *tokenRec, gross uint64) uint64 {
	return curve.FeeCeil(gross, rec.curve.Params().FeeBps)
}
