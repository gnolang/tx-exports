package launchpad_v2

func TokenCount() int { return byID.Size() }

func Phase(symbol string) string { return mustToken(symbol).phase.String() }


func ProgressBps(symbol string) int64 {
	rec := mustToken(symbol)
	if rec.phase == phaseAMM {
		return 10000
	}
	return toInt(rec.curve.ProgressBps())
}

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


func Liabilities() int64 {
	var total uint64 = protocolFees
	byID.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*tokenRec)
		total += rec.reserve() + rec.creatorFees
		return false
	})
	return toInt(total)
}

func Treasury() address { return treasury }
