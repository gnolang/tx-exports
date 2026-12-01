package laws

import (
	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/walras"
	"gno.land/p/nt/ufmt/v0"
)

// 1. AvellanedaStoikov — Inventory-skewed dynamic market maker.
// Shifts reservation price down when vault holds excess base inventory, and up when short.
type AvellanedaStoikov struct {
	RefPrice      int64 // Anchor mid price (scaled by PriceScale)
	HalfSpreadBps int64 // Half-spread in bps (e.g. 50 = 0.50% each side)
	SkewBps       int64 // Max reservation price skew in bps at 100% inventory imbalance
	TargetBase    int64 // Target base inventory (> 0)
	Slope         int64 // Base units traded per 1% (10_000 units of PriceScale) move beyond spread
	MaxClip       int64 // Max base units per batch
}

func NewAvellanedaStoikov(refPrice, halfSpreadBps, skewBps, targetBase, slope, maxClip int64) (*AvellanedaStoikov, error) {
	if refPrice <= 0 || halfSpreadBps < 0 || halfSpreadBps >= 5000 || skewBps < 0 || skewBps >= 5000 || targetBase <= 0 || slope <= 0 || maxClip <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &AvellanedaStoikov{
		RefPrice:      refPrice,
		HalfSpreadBps: halfSpreadBps,
		SkewBps:       skewBps,
		TargetBase:    targetBase,
		Slope:         slope,
		MaxClip:       maxClip,
	}, nil
}

func (a *AvellanedaStoikov) Kind() string { return "Avellaneda-Stoikov" }

func (a *AvellanedaStoikov) ReservationPrice(ctx MarketContext) int64 {
	// Imbalance ratio in [-BpsScale, +BpsScale]: positive => excess base => lower reservation price.
	diff := ctx.VaultBase - a.TargetBase
	absDiff := diff
	if absDiff < 0 {
		absDiff = -absDiff
	}
	ratioBps, ok := walras.MulDivDown(absDiff, BpsScale, a.TargetBase)
	if !ok || ratioBps > BpsScale {
		ratioBps = BpsScale
	}
	skewShift, ok := walras.MulDivDown(a.RefPrice, ratioBps*a.SkewBps, BpsScale*BpsScale)
	if !ok {
		skewShift = 0
	}
	r := a.RefPrice
	if diff > 0 {
		r -= skewShift
	} else if diff < 0 {
		r += skewShift
	}
	if r < 1 {
		r = 1
	}
	return r
}

func (a *AvellanedaStoikov) Demand(price int64, ctx MarketContext) int64 {
	if price <= 0 {
		return 0
	}
	r := a.ReservationPrice(ctx)
	halfSpread, ok := walras.MulDivDown(r, a.HalfSpreadBps, BpsScale)
	if !ok {
		halfSpread = 0
	}
	bid := r - halfSpread
	ask := r + halfSpread

	// 1% price step = r / 100 (at least 1 to avoid div-by-zero).
	step := r / 100
	if step < 1 {
		step = 1
	}

	if price < bid {
		qty, ok := walras.MulDivDown(bid-price, a.Slope, step)
		if !ok || qty > a.MaxClip {
			return a.MaxClip
		}
		return qty
	}
	if price > ask {
		qty, ok := walras.MulDivDown(price-ask, a.Slope, step)
		if !ok || qty > a.MaxClip {
			return -a.MaxClip
		}
		return -qty
	}
	return 0
}

func (a *AvellanedaStoikov) Describe() string {
	return ufmt.Sprintf("Avellaneda-Stoikov(ref=%d, spread=%dbps, skew=%dbps, target=%d)", a.RefPrice, a.HalfSpreadBps*2, a.SkewBps, a.TargetBase)
}

// 2. ConcentratedBand — Concentrated liquidity band [PriceMin, PriceMax] targeting an exact
// inventory fraction proportional to (PriceMax - p) / (PriceMax - PriceMin).
type ConcentratedBand struct {
	PriceMin  int64
	PriceMax  int64
	TotalBase int64 // Target base inventory at PriceMin (0 at PriceMax)
}

func NewConcentratedBand(pMin, pMax, totalBase int64) (*ConcentratedBand, error) {
	if pMin <= 0 || pMax <= pMin || totalBase <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &ConcentratedBand{
		PriceMin:  pMin,
		PriceMax:  pMax,
		TotalBase: totalBase,
	}, nil
}

func (c *ConcentratedBand) Kind() string { return "Concentrated-Band" }

func (c *ConcentratedBand) Demand(price int64, ctx MarketContext) int64 {
	if price <= 0 {
		return 0
	}
	var targetBase int64
	if price <= c.PriceMin {
		targetBase = c.TotalBase
	} else if price >= c.PriceMax {
		targetBase = 0
	} else {
		q, ok := walras.MulDivDown(c.TotalBase, c.PriceMax-price, c.PriceMax-c.PriceMin)
		if !ok {
			q = 0
		}
		targetBase = q
	}
	// Desired trade = targetBase(p) - current VaultBase (strictly non-increasing in price!).
	return targetBase - ctx.VaultBase
}

func (c *ConcentratedBand) Describe() string {
	return ufmt.Sprintf("ConcentratedBand([%d..%d], cap=%d)", c.PriceMin, c.PriceMax, c.TotalBase)
}

// 3. DutchTWAMM — Zero-keeper time-decaying auction / TWAMM driven purely by BlockHeight.
// For IsBuy=false (selling base): reservation price decays from StartPrice -> EndPrice as height advances.
// For IsBuy=true (buying base): reservation price rises from StartPrice -> EndPrice as height advances.
type DutchTWAMM struct {
	StartHeight int64
	EndHeight   int64
	StartPrice  int64
	EndPrice    int64
	TotalQty    int64
	IsBuy       bool
}

func NewDutchTWAMM(startH, endH, startP, endP, totalQty int64, isBuy bool) (*DutchTWAMM, error) {
	if endH <= startH || startP <= 0 || endP <= 0 || totalQty <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &DutchTWAMM{
		StartHeight: startH,
		EndHeight:   endH,
		StartPrice:  startP,
		EndPrice:    endP,
		TotalQty:    totalQty,
		IsBuy:       isBuy,
	}, nil
}

func (d *DutchTWAMM) Kind() string { return "Dutch-TWAMM" }

func (d *DutchTWAMM) ActiveThreshold(height int64) (limitPrice int64, unlockedQty int64) {
	if height <= d.StartHeight {
		return d.StartPrice, 0
	}
	span := d.EndHeight - d.StartHeight
	elapsed := height - d.StartHeight
	if elapsed >= span {
		return d.EndPrice, d.TotalQty
	}
	unlocked, ok := walras.MulDivDown(d.TotalQty, elapsed, span)
	if !ok {
		unlocked = d.TotalQty
	}
	var lim int64
	if d.EndPrice >= d.StartPrice {
		delta, _ := walras.MulDivDown(d.EndPrice-d.StartPrice, elapsed, span)
		lim = d.StartPrice + delta
	} else {
		delta, _ := walras.MulDivDown(d.StartPrice-d.EndPrice, elapsed, span)
		lim = d.StartPrice - delta
	}
	if lim < 1 {
		lim = 1
	}
	return lim, unlocked
}

func (d *DutchTWAMM) Demand(price int64, ctx MarketContext) int64 {
	if price <= 0 {
		return 0
	}
	lim, unlocked := d.ActiveThreshold(ctx.BlockHeight)
	if unlocked <= 0 {
		return 0
	}
	if d.IsBuy {
		if price <= lim {
			return unlocked
		}
		return 0
	}
	// Selling base: willing to sell when market price >= decaying threshold.
	if price >= lim {
		return -unlocked
	}
	return 0
}

func (d *DutchTWAMM) Describe() string {
	side := "SELL"
	if d.IsBuy {
		side = "BUY"
	}
	return ufmt.Sprintf("DutchTWAMM(%s qty=%d, h=%d..%d, p=%d->%d)", side, d.TotalQty, d.StartHeight, d.EndHeight, d.StartPrice, d.EndPrice)
}

// 4. PiecewiseLadder — Discrete multi-level limit ladder (bids & asks in one curve).
type Knot struct {
	Price int64
	Qty   int64 // >0 buy if price <= Knot.Price; <0 sell if price >= Knot.Price
}

type PiecewiseLadder struct {
	Knots []Knot
}

func NewPiecewiseLadder(knots []Knot) (*PiecewiseLadder, error) {
	if len(knots) == 0 || len(knots) > 16 {
		return nil, ErrInvalidLawParams
	}
	cp := make([]Knot, len(knots))
	for i, k := range knots {
		if k.Price <= 0 || k.Qty == 0 {
			return nil, ErrInvalidLawParams
		}
		cp[i] = k
	}
	return &PiecewiseLadder{Knots: cp}, nil
}

func (l *PiecewiseLadder) Kind() string { return "Piecewise-Ladder" }

func (l *PiecewiseLadder) Demand(price int64, _ MarketContext) int64 {
	if price <= 0 {
		return 0
	}
	var total int64
	for _, k := range l.Knots {
		if k.Qty > 0 && price <= k.Price {
			total += k.Qty
		} else if k.Qty < 0 && price >= k.Price {
			total += k.Qty
		}
	}
	return total
}

func (l *PiecewiseLadder) Describe() string {
	return ufmt.Sprintf("PiecewiseLadder(%d levels)", len(l.Knots))
}

// 5. CompositeLaw — Algebraic sum of two canonical laws (preserves monotonicity).
type CompositeLaw struct {
	A Law
	B Law
}

func Sum(a, b Law) (*CompositeLaw, error) {
	if !IsCanonical(a) || !IsCanonical(b) {
		return nil, ErrNonCanonicalLaw
	}
	return &CompositeLaw{A: a, B: b}, nil
}

func (c *CompositeLaw) Kind() string { return "Composite" }

func (c *CompositeLaw) Demand(price int64, ctx MarketContext) int64 {
	return c.A.Demand(price, ctx) + c.B.Demand(price, ctx)
}

func (c *CompositeLaw) Describe() string {
	return ufmt.Sprintf("Sum(%s + %s)", c.A.Kind(), c.B.Kind())
}
