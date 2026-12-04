package walras

import "errors"

var (
	ErrInvalidBounds = errors.New("walras: invalid price bounds")
	ErrInvalidFee    = errors.New("walras: fee bps must be in [0, 1000)")
)

// Participant represents a functional liquidity vault or trader intent in a batch.
// Demand(price) MUST be monotonically non-increasing in price:
//   - > 0: wants to buy base units (paying quote)
//   - < 0: wants to sell -Demand(price) base units (receiving quote)
//   - 0: neutral at this price
type Participant struct {
	ID          string
	MaxBuy      int64 // Hard cap on base units bought
	MaxSell     int64 // Escrowed base units available to sell
	QuoteBudget int64 // Escrowed quote units available to spend
	Demand      func(price int64) int64
}

// Fill records the exact cleared delta for a single participant.
// BaseDelta > 0 means participant bought base and paid QuoteDelta (< 0).
// BaseDelta < 0 means participant sold base and received QuoteDelta (> 0).
type Fill struct {
	ID         string
	BaseDelta  int64 // +base received, -base sold
	QuoteDelta int64 // -quote paid, +quote received
	FeePaid    int64 // quote fee contributed by this participant
}

// Result is the deterministic Walrasian batch clearing outcome.
type Result struct {
	ClearingPrice   int64  // Uniform clearing price p* (scaled by PriceScale)
	MatchedBase     int64  // Total base units matched (sum buys == sum sells)
	GrossQuote      int64  // Total quote paid by buyers
	NetQuotePaidOut int64  // Total quote distributed to sellers
	ProtocolFee     int64  // Total fee + rounding surplus retained by protocol (>= 0)
	ExcessDemand    int64  // Residual Z(p*) before rationing
	Iterations      int    // Bisection steps executed
	Fills           []Fill // Per-participant settled deltas (same order as input)
}

// EffectiveDemand returns a participant's clamped signed base demand at price p.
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
		// Maximum base affordable so MulDivUp(base, price, PriceScale) <= QuoteBudget.
		afford, ok := MulDivDown(p.QuoteBudget, PriceScale, price)
		if !ok {
			afford = maxInt64
		}
		// Guard against ceil rounding pushing cost 1 unit over QuoteBudget.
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

// EvaluateAggregate computes TotalBuy, TotalSell, and ExcessDemand Z(p) = TotalBuy - TotalSell.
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

// Solve finds the uniform Walrasian equilibrium clearing price p* in [pMin, pMax]
// and settles exact, zero-dust integer fills with pro-rata rationing.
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

	// Check boundary feasibility.
	bMin, sMin, zMin := EvaluateAggregate(participants, pMin)
	bMax, sMax, zMax := EvaluateAggregate(participants, pMax)

	var bestPrice int64
	iters := 0

	switch {
	case zMin <= 0:
		// Excess supply already at lowest price -> pMin is the closest clearing point.
		bestPrice = pMin
		if bMin == 0 || sMin == 0 {
			return Result{ClearingPrice: pMin, ExcessDemand: zMin, Fills: emptyFills}, nil
		}
	case zMax >= 0:
		// Excess demand even at highest price -> pMax is the closest clearing point.
		bestPrice = pMax
		if bMax == 0 || sMax == 0 {
			return Result{ClearingPrice: pMax, ExcessDemand: zMax, Fills: emptyFills}, nil
		}
	default:
		// Strict sign change: z(lo) > 0 and z(hi) < 0. Monotonic bisection converges in <= 63 steps.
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
	// Tie-break on smaller |Z(p)|.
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

	// Allocate exact base fills so sum(buys) == matched == sum(sells).
	buyAlloc := allocateProRata(demands, true, totalBuy, matched)
	sellAlloc := allocateProRata(demands, false, totalSell, matched)

	var grossQuote, netQuoteOut int64
	for i := 0; i < n; i++ {
		if buyAlloc[i] > 0 {
			cost, ok := MulDivUp(buyAlloc[i], price, PriceScale)
			if !ok {
				panic("walras: buyer quote overflow")
			}
			// EffectiveDemand already guaranteed cost <= QuoteBudget.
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

	// Because buyers round UP and sellers round DOWN, grossQuote >= netQuoteOut ALWAYS holds.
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

// allocateProRata distributes target units deterministically across either buyers (isBuy=true)
// or sellers (isBuy=false), ensuring sum(alloc) == target with zero dust even if side weights saturated.
func allocateProRata(demands []int64, isBuy bool, sideTotal, target int64) []int64 {
	n := len(demands)
	alloc := make([]int64, n)
	if target <= 0 || sideTotal <= 0 {
		return alloc
	}

	// Compute exact 128-bit sum of side weights so pro-rata shares remain <= 100%
	// even if multiple MaxInt64 participants caused sideTotal to saturate at maxInt64.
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

	// Distribute deterministic remainder round-robin in index order, never exceeding original demand w.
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
