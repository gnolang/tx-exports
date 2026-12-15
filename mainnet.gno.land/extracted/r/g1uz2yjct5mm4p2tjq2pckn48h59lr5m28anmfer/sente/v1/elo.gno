package sente

// Elo in integers (the chain has no business with floats): the expected score
// comes from the standard logistic curve sampled every 50 rating points.
var expectTable = []int{500, 571, 640, 703, 760, 808, 849, 882, 909, 930, 947, 960, 969, 977, 983, 987, 991}

const kFactor = 32

// expected returns the per-mille expected score of a player rated `diff` above the opponent.
func expected(diff int) int {
	neg := diff < 0
	if neg {
		diff = -diff
	}
	i, rest := diff/50, diff%50
	var e int
	if i >= len(expectTable)-1 {
		e = expectTable[len(expectTable)-1]
	} else {
		e = expectTable[i] + (expectTable[i+1]-expectTable[i])*rest/50
	}
	if neg {
		return 1000 - e
	}
	return e
}

// eloDelta is the rating change of player A after scoring `score` per mille
// (1000 win, 500 draw, 0 loss) against B; B changes by the opposite amount.
func eloDelta(ra, rb, score int) int {
	d := kFactor * (score - expected(ra-rb))
	// round half away from zero
	if d >= 0 {
		return (d + 500) / 1000
	}
	return -((-d + 500) / 1000)
}
