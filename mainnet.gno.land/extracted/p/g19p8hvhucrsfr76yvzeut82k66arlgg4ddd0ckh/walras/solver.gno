package walras

import "errors"

var (
	ErrInvalidBounds = errors.New("walras: invalid price bounds")
	ErrInvalidFee    = errors.New("walras: fee bps must be in [0, 1000)")
)

type Participant struct {
	ID          string
	MaxBuy      int64
	MaxSell     int64
	QuoteBudget int64
	Demand      func(price int64) int64
}

type Fill struct {
	ID         string
	BaseDelta  int64
	QuoteDelta int64
	FeePaid    int64
}

type Result struct {
	ClearingPrice   int64
	MatchedBase     int64
	GrossQuote      int64
	NetQuotePaidOut int64
	ProtocolFee     int64
	ExcessDemand    int64
	Iterations      int
	Fills           []Fill
}

func EffectiveDemand(p Participant, price int64) int64 {
	if p.Demand == nil || price <= 0 {
		return 0
	}
	raw := p.Demand(price)
	if raw > 0 {
		capBuy := raw
		if p.MaxBuy >= 0 && capBuy > p.MaxBuy {
			capBuy = p.MaxBuy
		}
		if p.QuoteBudget <= 0 {
			return 0
		}

		afford, ok := MulDivDown(p.QuoteBudget, PriceScale, price)
		if !ok {
			afford = maxInt64
		}

		if afford > 0 {
			if cost, ok2 := MulDivUp(afford, price, PriceScale); !ok2 || cost > p.QuoteBudget {
				afford--
			}
		}
		if capBuy > afford {
			capBuy = afford
		}
		if capBuy < 0 {
			return 0
		}
		return capBuy
	}
	if raw < 0 {
		wantSell := safeNegAbs(raw)
		if p.MaxSell <= 0 {
			return 0
		}
		if wantSell > p.MaxSell {
			wantSell = p.MaxSell
		}
		return -wantSell
	}
	return 0
}

func EvaluateAggregate(participants []Participant, price int64) (totalBuy, totalSell, excess int64) {
	for _, p := range participants {
		d := EffectiveDemand(p, price)
		if d > 0 {
			totalBuy = satAdd(totalBuy, d)
		} else if d < 0 {
			totalSell = satAdd(totalSell, safeNegAbs(d))
		}
	}
	return totalBuy, totalSell, totalBuy - totalSell
}

func Solve(participants []Participant, pMin, pMax, feeBps int64) (Result, error) {
	if pMin <= 0 || pMax < pMin {
		return Result{}, ErrInvalidBounds
	}
	if feeBps < 0 || feeBps >= 1000 {
		return Result{}, ErrInvalidFee
	}
	n := len(participants)
	emptyFills := make([]Fill, n)
	for i, p := range participants {
		emptyFills[i] = Fill{ID: p.ID}
	}
	if n == 0 {
		return Result{Fills: emptyFills}, nil
	}

	bMin, sMin, zMin := EvaluateAggregate(participants, pMin)
	bMax, sMax, zMax := EvaluateAggregate(participants, pMax)

	var bestPrice int64
	iters := 0

	switch {
	case zMin <= 0:

		bestPrice = pMin
		if bMin == 0 || sMin == 0 {
			return Result{ClearingPrice: pMin, ExcessDemand: zMin, Fills: emptyFills}, nil
		}
	case zMax >= 0:

		bestPrice = pMax
		if bMax == 0 || sMax == 0 {
			return Result{ClearingPrice: pMax, ExcessDemand: zMax, Fills: emptyFills}, nil
		}
	default:

		lo, hi := pMin, pMax
		for hi-lo > 1 && iters < 64 {
			iters++
			mid := lo + (hi-lo)/2
			_, _, zMid := EvaluateAggregate(participants, mid)
			if zMid > 0 {
				lo = mid
			} else if zMid < 0 {
				hi = mid
			} else {
				lo = mid
				hi = mid
				break
			}
		}
		bestPrice = pickBestCandidate(participants, lo, hi)
	}

	return settleAtPrice(participants, bestPrice, feeBps, iters), nil
}

func pickBestCandidate(participants []Participant, lo, hi int64) int64 {
	if lo == hi {
		return lo
	}
	bLo, sLo, zLo := EvaluateAggregate(participants, lo)
	bHi, sHi, zHi := EvaluateAggregate(participants, hi)
	mLo := min64(bLo, sLo)
	mHi := min64(bHi, sHi)
	if mHi > mLo {
		return hi
	}
	if mLo > mHi {
		return lo
	}

	if abs64(zHi) < abs64(zLo) {
		return hi
	}
	return lo
}

func settleAtPrice(participants []Participant, price, feeBps int64, iters int) Result {
	n := len(participants)
	demands := make([]int64, n)
	var totalBuy, totalSell int64

	for i, p := range participants {
		d := EffectiveDemand(p, price)
		demands[i] = d
		if d > 0 {
			totalBuy = satAdd(totalBuy, d)
		} else if d < 0 {
			totalSell = satAdd(totalSell, safeNegAbs(d))
		}
	}

	matched := min64(totalBuy, totalSell)
	fills := make([]Fill, n)
	for i, p := range participants {
		fills[i] = Fill{ID: p.ID}
	}

	if matched == 0 {
		return Result{
			ClearingPrice: price,
			ExcessDemand:  totalBuy - totalSell,
			Iterations:    iters,
			Fills:         fills,
		}
	}

	buyAlloc := allocateProRata(demands, true, totalBuy, matched)
	sellAlloc := allocateProRata(demands, false, totalSell, matched)

	var grossQuote, netQuoteOut int64
	for i := 0; i < n; i++ {
		if buyAlloc[i] > 0 {
			cost, ok := MulDivUp(buyAlloc[i], price, PriceScale)
			if !ok {
				panic("walras: buyer quote overflow")
			}

			fills[i].BaseDelta = buyAlloc[i]
			fills[i].QuoteDelta = -cost
			if grossQuote > maxInt64-cost {
				panic("walras: gross quote sum overflow")
			}
			grossQuote += cost
		} else if sellAlloc[i] > 0 {
			grossProceeds, ok := MulDivDown(sellAlloc[i], price, PriceScale)
			if !ok {
				panic("walras: seller quote overflow")
			}
			fee, ok2 := MulDivUp(grossProceeds, feeBps, BpsScale)
			if !ok2 {
				panic("walras: fee overflow")
			}
			if fee > grossProceeds {
				fee = grossProceeds
			}
			net := grossProceeds - fee
			fills[i].BaseDelta = -sellAlloc[i]
			fills[i].QuoteDelta = net
			fills[i].FeePaid = fee
			if netQuoteOut > maxInt64-net {
				panic("walras: net quote sum overflow")
			}
			netQuoteOut += net
		}
	}

	protocolRev := grossQuote - netQuoteOut
	if protocolRev < 0 {
		panic("walras: conservation invariant violated")
	}

	return Result{
		ClearingPrice:   price,
		MatchedBase:     matched,
		GrossQuote:      grossQuote,
		NetQuotePaidOut: netQuoteOut,
		ProtocolFee:     protocolRev,
		ExcessDemand:    totalBuy - totalSell,
		Iterations:      iters,
		Fills:           fills,
	}
}

func allocateProRata(demands []int64, isBuy bool, sideTotal, target int64) []int64 {
	n := len(demands)
	alloc := make([]int64, n)
	if target <= 0 || sideTotal <= 0 {
		return alloc
	}

	var sumHi, sumLo uint64
	for _, d := range demands {
		var w int64
		if isBuy && d > 0 {
			w = d
		} else if !isBuy && d < 0 {
			w = safeNegAbs(d)
		}
		if w <= 0 {
			continue
		}
		uw := uint64(w)
		newLo := sumLo + uw
		if newLo < sumLo {
			sumHi++
		}
		sumLo = newLo
	}

	var shift uint
	for sumHi > 0 || sumLo > uint64(maxInt64) {
		sumLo = (sumLo >> 1) | (sumHi << 63)
		sumHi >>= 1
		shift++
	}
	denom := int64(sumLo)
	if denom <= 0 {
		return alloc
	}

	var assigned int64
	for i, d := range demands {
		var w int64
		if isBuy && d > 0 {
			w = d
		} else if !isBuy && d < 0 {
			w = safeNegAbs(d)
		}
		if w <= 0 {
			continue
		}
		if shift == 0 && denom == target {
			alloc[i] = w
			assigned += w
			continue
		}
		scaledW := int64(uint64(w) >> shift)
		share, ok := MulDivDown(scaledW, target, denom)
		if !ok {
			panic("walras: pro-rata overflow")
		}
		remCap := target - assigned
		if share > remCap {
			share = remCap
		}
		if share > w {
			share = w
		}
		alloc[i] = share
		assigned += share
	}

	rem := target - assigned
	for rem > 0 {
		progressed := false
		for i := 0; i < n && rem > 0; i++ {
			var w int64
			if isBuy && demands[i] > 0 {
				w = demands[i]
			} else if !isBuy && demands[i] < 0 {
				w = safeNegAbs(demands[i])
			}
			if w > alloc[i] {
				alloc[i]++
				rem--
				progressed = true
			}
		}
		if !progressed {
			break
		}
	}
	return alloc
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func abs64(a int64) int64 {
	return safeNegAbs(a)
}
