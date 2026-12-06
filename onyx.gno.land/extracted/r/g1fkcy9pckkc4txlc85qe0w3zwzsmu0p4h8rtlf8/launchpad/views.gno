package launchpad

// TokenCount is the number of launched tokens.
func TokenCount() int { return byID.Size() }

// Phase is "CURVE" while the token trades on its bonding curve and
// "GRADUATED" once it trades in its pool.
func Phase(symbol string) string { return mustToken(symbol).phase.String() }

// ProgressBps is how much of the curve is sold, in basis points. It is 10000
// for a graduated token.
func ProgressBps(symbol string) int64 {
	rec := mustToken(symbol)
	if rec.phase == phaseAMM {
		return 10000
	}
	return toInt(rec.curve.ProgressBps())
}

// QuoteBuy returns the tokens that gnotIn ugnot would buy right now, or 0 if
// the amount is too small. It does not apply the early buy limit and it is
// not a promise, the price moves with every trade.
func QuoteBuy(symbol string, gnotIn int64) int64 {
	rec := mustToken(symbol)
	if gnotIn <= 0 {
		return 0
	}
	gross := uint64(gnotIn)
	if rec.phase == phaseAMM {
		if gross < minTrade {
			return 0
		}
		out, err := rec.pool.QuoteBuy(gross)
		if err != nil {
			return 0
		}
		return toInt(out)
	}
	pl, ok := planCurveBuy(rec, gross)
	if !ok {
		return 0
	}
	return toInt(pl.tokens)
}

// QuoteSell returns the ugnot that selling tokensIn units would pay right
// now, after fees, or 0 if the amount is too small or too large.
func QuoteSell(symbol string, tokensIn int64) int64 {
	rec := mustToken(symbol)
	if tokensIn <= 0 {
		return 0
	}
	if rec.phase == phaseAMM {
		out, err := rec.pool.QuoteSell(uint64(tokensIn))
		if err != nil {
			return 0
		}
		return toInt(out)
	}
	gross, err := rec.curve.QuoteSell(uint64(tokensIn))
	if err != nil {
		return 0
	}
	return toInt(gross - feeOf(rec, gross))
}

// Liabilities is every ugnot this realm owes: the trading reserves of all
// tokens, unclaimed creator fees and unclaimed creation fees. The realm's
// GNOT balance should always be at least this much.
func Liabilities() int64 {
	var total uint64 = protocolFees
	byID.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*tokenRec)
		total += rec.reserve() + rec.creatorFees
		return false
	})
	return toInt(total)
}

// Treasury is the address that can claim creation fees.
func Treasury() address { return treasury }
