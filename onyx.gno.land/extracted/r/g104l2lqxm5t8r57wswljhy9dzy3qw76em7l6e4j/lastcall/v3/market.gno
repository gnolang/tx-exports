package lastcall

import (
	"math"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// spotALE is the current ALE price as a float, for pricing only.
func spotALE() float64 {
	return float64(priceMicro) / microPerALE
}

// strikeGrid returns the at-the-money strike and the strike step (= spread
// width), both in whole points.
func strikeGrid() (atm, step int64) {
	s := spotALE()
	atm = int64(math.Round(s))
	step = int64(math.Round(s * widthPct))
	if step < 1 {
		step = 1
	}
	if atm < 1 {
		atm = 1
	}
	return atm, step
}

// listSeries lists the four standard series expiring ticksAhead from now:
// two call spreads (ATM and one step out) and two put spreads (ATM and one
// step out). Series that already exist, or whose strikes would not be
// positive, are skipped.
func listSeries(ticksAhead int64) {
	expiry := currentTick + ticksAhead
	atm, step := strikeGrid()
	addSeries(true, atm, atm+step, expiry)
	addSeries(true, atm+step, atm+2*step, expiry)
	addSeries(false, atm, atm-step, expiry)
	addSeries(false, atm-step, atm-2*step, expiry)
	addFly(atm, step, expiry)
}

// addFly lists the butterfly centered on k with wings k ± w.
func addFly(k, w, expiry int64) {
	if k-w < 1 {
		return
	}
	id := ufmt.Sprintf("F%d-%d@T%s", k-w, k+w, padN(expiry, 4))
	if series.Has(id) {
		return
	}
	indexSeries(&Series{ID: id, IsFly: true, K: k, L: k + w, Expiry: expiry})
}

func addSeries(isCall bool, k, l, expiry int64) {
	if k < 1 || l < 1 {
		return
	}
	id := seriesID(isCall, k, l, expiry)
	if series.Has(id) {
		return
	}
	indexSeries(&Series{ID: id, IsCall: isCall, K: k, L: l, Expiry: expiry})
}

func indexSeries(s *Series) {
	series.Set(s.ID, s)
	expiry := s.Expiry
	var ids *avl.Tree
	if v := byExpiry.Get(padTick(expiry)); v != nil {
		ids = v.(*avl.Tree)
	} else {
		ids = avl.NewTree()
		byExpiry.Set(padTick(expiry), ids)
	}
	ids.Set(s.ID, true)
}

func seriesID(isCall bool, k, l, expiry int64) string {
	kind := "P"
	if isCall {
		kind = "C"
	}
	return ufmt.Sprintf("%s%d-%d@T%s", kind, k, l, padN(expiry, 4))
}

// padTick is the sortable key of a tick index in the avl trees.
func padTick(n int64) string {
	return padN(n, 7)
}

func padN(n int64, width int) string {
	s := ufmt.Sprintf("%d", n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

// ticksLeft is the time to expiry used for pricing, in ticks.
func ticksLeft(s *Series) int64 {
	return s.Expiry - currentTick
}

// isTradable reports whether the series can still be bought or sold.
func isTradable(s *Series) bool {
	return !s.Settled && !s.Refundable && ticksLeft(s) >= 1
}

// fairValue is the spread value in points at volatility vol.
func fairValue(s *Series, vol float64) float64 {
	return fairValueAt(s, spotALE(), vol)
}

// fairValueAt is the spread value in points if ALE were at S now.
func fairValueAt(s *Series, S, vol float64) float64 {
	return spreadValue(s, S, vol, float64(ticksLeft(s)))
}

// spreadValue is the Black-Scholes value in points of the series at spot S,
// volatility vol and T ticks before expiry.
func spreadValue(s *Series, S, vol, T float64) float64 {
	if s.IsFly {
		w := float64(s.L - s.K)
		k := float64(s.K)
		return optmath.CallSpread(S, k-w, k, vol, T) - optmath.CallSpread(S, k, k+w, vol, T)
	}
	if s.IsCall {
		return optmath.CallSpread(S, float64(s.K), float64(s.L), vol, T)
	}
	return optmath.PutSpread(S, float64(s.K), float64(s.L), vol, T)
}

// quote returns the house ask and bid for one contract, in ugnot.
//
// A spread's vega can change sign (deep in the money it is negative), so the
// ask takes the higher of the two widened-vol values and the bid the lower.
// Rounding always favors the vault: the ask is rounded up, the bid down.
// The result satisfies 0 <= bid < ask <= max payout.
func quote(s *Series) (ask, bid int64) {
	a := fairValue(s, sigma*(1+volSpread))
	b := fairValue(s, sigma*(1-volSpread))
	w := float64(s.Width())
	askPts := math.Min(math.Max(a, b)+minEdge, w)
	bidPts := math.Max(math.Min(a, b)-minEdge, 0)
	ask = int64(math.Ceil(askPts * float64(pointValue)))
	bid = int64(math.Floor(bidPts * float64(pointValue)))
	return ask, bid
}

// seriesGreeks are the Greeks of one contract, in points.
func seriesGreeks(s *Series, S, vol, T float64) optmath.Greeks {
	if s.IsFly {
		k, w := float64(s.K), float64(s.L-s.K)
		a := optmath.SpreadGreeks(true, S, k-w, k, vol, T)
		b := optmath.SpreadGreeks(true, S, k, k+w, vol, T)
		return optmath.Greeks{Delta: a.Delta - b.Delta, Gamma: a.Gamma - b.Gamma, Vega: a.Vega - b.Vega, Theta: a.Theta - b.Theta}
	}
	return optmath.SpreadGreeks(s.IsCall, S, float64(s.K), float64(s.L), vol, T)
}

// midValue is the fair value of one contract in ugnot (for display).
func midValue(s *Series) int64 {
	return int64(math.Round(fairValue(s, sigma) * float64(pointValue)))
}

// intrinsicPayout is what one contract pays if ALE settles at pxMicro,
// rounded down to the ugnot.
func intrinsicPayout(s *Series, pxMicro int64) int64 {
	var diffMicro int64
	if s.IsFly {
		dist := pxMicro - s.K*microPerALE
		if dist < 0 {
			dist = -dist
		}
		diffMicro = s.Width()*microPerALE - dist
	} else if s.IsCall {
		diffMicro = pxMicro - s.K*microPerALE
	} else {
		diffMicro = s.K*microPerALE - pxMicro
	}
	if diffMicro <= 0 {
		return 0
	}
	if capMicro := s.Width() * microPerALE; diffMicro > capMicro {
		diffMicro = capMicro
	}
	// pointValue ugnot per point = pointValue ugnot per microPerALE micro-ALE.
	return diffMicro * pointValue / microPerALE
}
