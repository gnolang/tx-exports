package laws

import (
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-continuum418/walras"
)

const (
	maxInt64 = int64(^uint64(0) >> 1)
	minInt64 = -maxInt64 - 1
)

func satAdd64(a, b int64) int64 {
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	if b < 0 && a < minInt64-b {
		return minInt64
	}
	return a + b
}

func satSub64(a, b int64) int64 {
	if b < 0 {
		if b == minInt64 {
			return satAdd64(a, maxInt64)
		}
		return satAdd64(a, -b)
	}
	if a < minInt64+b {
		return minInt64
	}
	return a - b
}

func safeNegAbs64(x int64) int64 {
	if x == minInt64 {
		return maxInt64
	}
	if x < 0 {
		return -x
	}
	return x
}

// 1. AvellanedaStoikov - Inventory-skewed dynamic market maker.
// Shifts reservation price down when vault holds excess base inventory, and up when short.
// All fields are unexported to guarantee immutability and constructor invariant enforcement.
type AvellanedaStoikov struct {
	refPrice      int64 // Anchor mid price (scaled by PriceScale)
	halfSpreadBps int64 // Half-spread in bps (e.g. 50 = 0.50% each side)
	skewBps       int64 // Max reservation price skew in bps at 100% inventory imbalance
	targetBase    int64 // Target base inventory (> 0)
	slope         int64 // Base units traded per 1% move beyond spread
	maxClip       int64 // Max base units per batch
	valid         bool
}

func NewAvellanedaStoikov(refPrice, halfSpreadBps, skewBps, targetBase, slope, maxClip int64) (*AvellanedaStoikov, error) {
	if refPrice <= 0 || halfSpreadBps < 0 || halfSpreadBps >= 5000 || skewBps < 0 || skewBps >= 5000 || targetBase <= 0 || slope <= 0 || maxClip <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &AvellanedaStoikov{
		refPrice:      refPrice,
		halfSpreadBps: halfSpreadBps,
		skewBps:       skewBps,
		targetBase:    targetBase,
		slope:         slope,
		maxClip:       maxClip,
		valid:         true,
	}, nil
}

func (a *AvellanedaStoikov) Kind() string         { return "Avellaneda-Stoikov" }
func (a *AvellanedaStoikov) RefPrice() int64      { return a.refPrice }
func (a *AvellanedaStoikov) HalfSpreadBps() int64 { return a.halfSpreadBps }
func (a *AvellanedaStoikov) SkewBps() int64       { return a.skewBps }
func (a *AvellanedaStoikov) TargetBase() int64    { return a.targetBase }
func (a *AvellanedaStoikov) Slope() int64         { return a.slope }
func (a *AvellanedaStoikov) MaxClip() int64       { return a.maxClip }

func (a *AvellanedaStoikov) Clone() Law {
	if a == nil {
		return nil
	}
	cp := *a
	return &cp
}

func (a *AvellanedaStoikov) ReservationPrice(ctx MarketContext) int64 {
	if a == nil || !a.valid {
		return 1
	}
	// Imbalance ratio in [-BpsScale, +BpsScale]: positive => excess base => lower reservation price.
	diff := satSub64(ctx.VaultBase, a.targetBase)
	absDiff := safeNegAbs64(diff)
	ratioBps, ok := walras.MulDivDown(absDiff, BpsScale, a.targetBase)
	if !ok || ratioBps > BpsScale {
		ratioBps = BpsScale
	}
	skewShift, ok := walras.MulDivDown(a.refPrice, ratioBps*a.skewBps, BpsScale*BpsScale)
	if !ok {
		skewShift = maxInt64
	}
	r := a.refPrice
	if diff > 0 {
		r = satSub64(r, skewShift)
	} else if diff < 0 {
		r = satAdd64(r, skewShift)
	}
	if r < 1 {
		r = 1
	}
	return r
}

func (a *AvellanedaStoikov) Demand(price int64, ctx MarketContext) int64 {
	if a == nil || !a.valid || price <= 0 {
		return 0
	}
	r := a.ReservationPrice(ctx)
	halfSpread, ok := walras.MulDivDown(r, a.halfSpreadBps, BpsScale)
	if !ok {
		halfSpread = maxInt64
	}
	bid := satSub64(r, halfSpread)
	if bid < 0 {
		bid = 0
	}
	ask := satAdd64(r, halfSpread)

	// 1% price step = r / 100 (at least 1 to avoid div-by-zero).
	step := r / 100
	if step < 1 {
		step = 1
	}

	if price < bid {
		qty, ok := walras.MulDivDown(bid-price, a.slope, step)
		if !ok || qty > a.maxClip {
			return a.maxClip
		}
		return qty
	}
	if price > ask {
		qty, ok := walras.MulDivDown(price-ask, a.slope, step)
		if !ok || qty > a.maxClip {
			return -a.maxClip
		}
		return -qty
	}
	return 0
}

func (a *AvellanedaStoikov) Describe() string {
	if a == nil || !a.valid {
		return "Avellaneda-Stoikov(invalid)"
	}
	return ufmt.Sprintf("Avellaneda-Stoikov(ref=%d, spread=%dbps, skew=%dbps, target=%d)", a.refPrice, a.halfSpreadBps*2, a.skewBps, a.targetBase)
}

// 2. ConcentratedBand - Concentrated liquidity band [priceMin, priceMax] targeting an exact
// inventory fraction proportional to (priceMax - p) / (priceMax - priceMin).
type ConcentratedBand struct {
	priceMin  int64
	priceMax  int64
	totalBase int64 // Target base inventory at priceMin (0 at priceMax)
	valid     bool
}

func NewConcentratedBand(pMin, pMax, totalBase int64) (*ConcentratedBand, error) {
	if pMin <= 0 || pMax <= pMin || totalBase <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &ConcentratedBand{
		priceMin:  pMin,
		priceMax:  pMax,
		totalBase: totalBase,
		valid:     true,
	}, nil
}

func (c *ConcentratedBand) Kind() string     { return "Concentrated-Band" }
func (c *ConcentratedBand) PriceMin() int64  { return c.priceMin }
func (c *ConcentratedBand) PriceMax() int64  { return c.priceMax }
func (c *ConcentratedBand) TotalBase() int64 { return c.totalBase }

func (c *ConcentratedBand) Clone() Law {
	if c == nil {
		return nil
	}
	cp := *c
	return &cp
}

func (c *ConcentratedBand) Demand(price int64, ctx MarketContext) int64 {
	if c == nil || !c.valid || price <= 0 {
		return 0
	}
	var targetBase int64
	if price <= c.priceMin {
		targetBase = c.totalBase
	} else if price >= c.priceMax {
		targetBase = 0
	} else {
		q, ok := walras.MulDivDown(c.totalBase, c.priceMax-price, c.priceMax-c.priceMin)
		if !ok {
			q = 0
		}
		targetBase = q
	}
	// Desired trade = targetBase(p) - current VaultBase (strictly non-increasing in price!).
	return satSub64(targetBase, ctx.VaultBase)
}

func (c *ConcentratedBand) Describe() string {
	if c == nil || !c.valid {
		return "ConcentratedBand(invalid)"
	}
	return ufmt.Sprintf("ConcentratedBand([%d..%d], cap=%d)", c.priceMin, c.priceMax, c.totalBase)
}

// 3. DutchTWAMM - Zero-keeper time-decaying auction / TWAMM driven purely by BlockHeight.
// Subtracts ctx.CumulativeFilled from unlocked quantity so multi-batch clearing never exceeds totalQty.
type DutchTWAMM struct {
	startHeight int64
	endHeight   int64
	startPrice  int64
	endPrice    int64
	totalQty    int64
	isBuy       bool
	valid       bool
}

func NewDutchTWAMM(startH, endH, startP, endP, totalQty int64, isBuy bool) (*DutchTWAMM, error) {
	if startH < 0 || endH <= startH || startP <= 0 || endP <= 0 || totalQty <= 0 {
		return nil, ErrInvalidLawParams
	}
	return &DutchTWAMM{
		startHeight: startH,
		endHeight:   endH,
		startPrice:  startP,
		endPrice:    endP,
		totalQty:    totalQty,
		isBuy:       isBuy,
		valid:       true,
	}, nil
}

func (d *DutchTWAMM) Kind() string       { return "Dutch-TWAMM" }
func (d *DutchTWAMM) StartHeight() int64 { return d.startHeight }
func (d *DutchTWAMM) EndHeight() int64   { return d.endHeight }
func (d *DutchTWAMM) StartPrice() int64  { return d.startPrice }
func (d *DutchTWAMM) EndPrice() int64    { return d.endPrice }
func (d *DutchTWAMM) TotalQty() int64    { return d.totalQty }
func (d *DutchTWAMM) IsBuy() bool        { return d.isBuy }

func (d *DutchTWAMM) Clone() Law {
	if d == nil {
		return nil
	}
	cp := *d
	return &cp
}

func (d *DutchTWAMM) ActiveThreshold(height int64) (limitPrice int64, unlockedQty int64) {
	if d == nil || !d.valid {
		return 1, 0
	}
	if height <= d.startHeight {
		return d.startPrice, 0
	}
	if height >= d.endHeight {
		return d.endPrice, d.totalQty
	}
	span := d.endHeight - d.startHeight
	elapsed := height - d.startHeight
	unlocked, ok := walras.MulDivDown(d.totalQty, elapsed, span)
	if !ok {
		unlocked = d.totalQty
	}
	var lim int64
	if d.endPrice >= d.startPrice {
		delta, _ := walras.MulDivDown(d.endPrice-d.startPrice, elapsed, span)
		lim = satAdd64(d.startPrice, delta)
	} else {
		delta, _ := walras.MulDivDown(d.startPrice-d.endPrice, elapsed, span)
		lim = satSub64(d.startPrice, delta)
	}
	if lim < 1 {
		lim = 1
	}
	return lim, unlocked
}

func (d *DutchTWAMM) Demand(price int64, ctx MarketContext) int64 {
	if d == nil || !d.valid || price <= 0 {
		return 0
	}
	lim, unlocked := d.ActiveThreshold(ctx.BlockHeight)
	if unlocked <= 0 {
		return 0
	}
	filled := ctx.CumulativeFilled
	if filled < 0 {
		filled = 0
	}
	rem := unlocked - filled
	if rem <= 0 {
		return 0
	}
	if d.isBuy {
		if price <= lim {
			return rem
		}
		return 0
	}
	// Selling base: willing to sell when market price >= decaying threshold.
	if price >= lim {
		return -rem
	}
	return 0
}

func (d *DutchTWAMM) Describe() string {
	if d == nil || !d.valid {
		return "DutchTWAMM(invalid)"
	}
	side := "SELL"
	if d.isBuy {
		side = "BUY"
	}
	return ufmt.Sprintf("DutchTWAMM(%s qty=%d, h=%d..%d, p=%d->%d)", side, d.totalQty, d.startHeight, d.endHeight, d.startPrice, d.endPrice)
}

// 4. PiecewiseLadder - Discrete multi-level limit ladder (bids & asks in one curve).
type Knot struct {
	Price int64
	Qty   int64 // >0 buy if price <= Knot.Price; <0 sell if price >= Knot.Price
}

type PiecewiseLadder struct {
	knots []Knot
	valid bool
}

func NewPiecewiseLadder(knots []Knot) (*PiecewiseLadder, error) {
	if len(knots) == 0 || len(knots) > 16 {
		return nil, ErrInvalidLawParams
	}
	cp := make([]Knot, len(knots))
	for i, k := range knots {
		if k.Price <= 0 || k.Qty == 0 || k.Qty == minInt64 {
			return nil, ErrInvalidLawParams
		}
		cp[i] = k
	}
	return &PiecewiseLadder{knots: cp, valid: true}, nil
}

func (l *PiecewiseLadder) Kind() string { return "Piecewise-Ladder" }

func (l *PiecewiseLadder) Knots() []Knot {
	if l == nil || len(l.knots) == 0 {
		return nil
	}
	cp := make([]Knot, len(l.knots))
	copy(cp, l.knots)
	return cp
}

func (l *PiecewiseLadder) Clone() Law {
	if l == nil {
		return nil
	}
	cp := make([]Knot, len(l.knots))
	copy(cp, l.knots)
	return &PiecewiseLadder{knots: cp, valid: l.valid}
}

func (l *PiecewiseLadder) Demand(price int64, _ MarketContext) int64 {
	if l == nil || !l.valid || price <= 0 {
		return 0
	}
	// Separate saturating buy and sell accumulators guarantee order-independent
	// non-increasing monotonicity even when knot quantities approach MaxInt64.
	var satBuy, satSell int64
	for _, k := range l.knots {
		if k.Qty > 0 && price <= k.Price {
			satBuy = satAdd64(satBuy, k.Qty)
		} else if k.Qty < 0 && price >= k.Price {
			satSell = satAdd64(satSell, -k.Qty)
		}
	}
	return satBuy - satSell
}

func (l *PiecewiseLadder) Describe() string {
	if l == nil || !l.valid {
		return "PiecewiseLadder(invalid)"
	}
	return ufmt.Sprintf("PiecewiseLadder(%d levels)", len(l.knots))
}

// 5. CompositeLaw - Algebraic sum of canonical laws (preserves monotonicity and caps leaf count <= 8).
type CompositeLaw struct {
	a      Law
	b      Law
	leaves int
	valid  bool
}

func Sum(a, b Law) (*CompositeLaw, error) {
	if !IsCanonical(a) || !IsCanonical(b) {
		return nil, ErrNonCanonicalLaw
	}
	totalLeaves := leafCount(a) + leafCount(b)
	if totalLeaves > MaxCompositeLeaves {
		return nil, ErrCompositeLeafCap
	}
	return &CompositeLaw{
		a:      a.Clone(),
		b:      b.Clone(),
		leaves: totalLeaves,
		valid:  true,
	}, nil
}

func (c *CompositeLaw) Kind() string { return "Composite" }
func (c *CompositeLaw) Left() Law    { return c.a.Clone() }
func (c *CompositeLaw) Right() Law   { return c.b.Clone() }
func (c *CompositeLaw) Leaves() int  { return c.leaves }

func (c *CompositeLaw) Clone() Law {
	if c == nil {
		return nil
	}
	var left, right Law
	if c.a != nil {
		left = c.a.Clone()
	}
	if c.b != nil {
		right = c.b.Clone()
	}
	return &CompositeLaw{
		a:      left,
		b:      right,
		leaves: c.leaves,
		valid:  c.valid,
	}
}

func (c *CompositeLaw) Demand(price int64, ctx MarketContext) int64 {
	if c == nil || !c.valid || price <= 0 {
		return 0
	}
	return satAdd64(c.a.Demand(price, ctx), c.b.Demand(price, ctx))
}

func (c *CompositeLaw) Describe() string {
	if c == nil || !c.valid {
		return "Composite(invalid)"
	}
	return ufmt.Sprintf("Sum(%s + %s)", c.a.Kind(), c.b.Kind())
}
