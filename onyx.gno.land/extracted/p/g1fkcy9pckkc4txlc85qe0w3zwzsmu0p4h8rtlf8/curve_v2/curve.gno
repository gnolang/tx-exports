package curve_v2

// Curve is the state of one bonding curve.
type Curve struct {
	p  Params
	vx uint64 // virtual token reserve
	vy uint64 // virtual quote reserve
}

// NewCurve validates p and returns a fresh curve.
func NewCurve(p Params) (*Curve, error) {
	if err := p.Validate(); err != nil {
		return nil, err
	}
	return &Curve{p: p, vx: p.VX0, vy: p.VY0}, nil
}

func (c *Curve) Params() Params        { return c.p }
func (c *Curve) VirtualTokens() uint64 { return c.vx }
func (c *Curve) VirtualQuote() uint64  { return c.vy }

// Sold is the number of token units bought from the curve and not sold back.
func (c *Curve) Sold() uint64 { return c.p.VX0 - c.vx }

// Remaining is the number of token units still for sale on the curve.
func (c *Curve) Remaining() uint64 { return c.vx - c.p.vxEnd() }

// RealQuote is the quote actually held for this curve, in ugnot.
func (c *Curve) RealQuote() uint64 { return c.vy - c.p.VY0 }

// Complete reports whether every curve token has been sold.
func (c *Curve) Complete() bool { return c.vx == c.p.vxEnd() }

// ProgressBps is the share of curve tokens sold, in basis points.
func (c *Curve) ProgressBps() uint64 {
	v, _ := mulDivFloor(c.Sold(), BpsDenominator, c.p.CurveTokens)
	return v
}

// SpotPrice returns floor(vy*scale/vx), the marginal price in ugnot per token
// unit multiplied by scale. Use scale 1e12 for ugnot per million tokens when
// the token has 6 decimals.
func (c *Curve) SpotPrice(scale uint64) uint64 {
	v, _ := mulDivFloor(c.vy, scale, c.vx)
	return v
}

// quoteBuy computes a buy without changing state. tokens is 0 when no trade
// is possible. When the buy reaches the end of the curve it is a partial fill,
// used is less than quoteIn and the caller must refund the rest.
func (c *Curve) quoteBuy(quoteIn uint64) (tokens, used, newVx, newVy uint64) {
	if quoteIn == 0 || c.Complete() {
		return 0, 0, c.vx, c.vy
	}
	end := c.p.vxEnd()
	hi, lo := mul(c.vx, c.vy)

	if ny, fits := add(c.vy, quoteIn); fits {
		nx, ok := ceilDiv128(hi, lo, ny)
		if !ok {
			return 0, 0, c.vx, c.vy
		}
		if nx >= end {
			if nx >= c.vx {
				return 0, 0, c.vx, c.vy // rounds to zero tokens
			}
			return c.vx - nx, quoteIn, nx, ny
		}
	}
	// The buy reaches or passes the end of the curve: fill exactly what is
	// left and charge exactly what that costs.
	ny, ok := ceilDiv128(hi, lo, end)
	if !ok || ny <= c.vy || ny-c.vy > quoteIn {
		return 0, 0, c.vx, c.vy
	}
	return c.vx - end, ny - c.vy, end, ny
}

// QuoteBuy returns what quoteIn would buy. tokensOut is 0 if nothing can be
// bought. quoteUsed is at most quoteIn and is smaller only on the final fill.
func (c *Curve) QuoteBuy(quoteIn uint64) (tokensOut, quoteUsed uint64) {
	t, u, _, _ := c.quoteBuy(quoteIn)
	return t, u
}

// Buy executes QuoteBuy and updates the reserves.
func (c *Curve) Buy(quoteIn uint64) (tokensOut, quoteUsed uint64) {
	t, u, nx, ny := c.quoteBuy(quoteIn)
	if t == 0 {
		return 0, 0
	}
	c.vx, c.vy = nx, ny
	return t, u
}

func (c *Curve) quoteSell(tokensIn uint64) (out, newVx, newVy uint64, err error) {
	if tokensIn == 0 {
		return 0, 0, 0, ErrZeroAmount
	}
	if c.Complete() {
		return 0, 0, 0, ErrCurveComplete
	}
	if tokensIn > c.Sold() {
		return 0, 0, 0, ErrExceedsSold
	}
	hi, lo := mul(c.vx, c.vy)
	nx := c.vx + tokensIn // at most VX0, cannot overflow
	ny, ok := ceilDiv128(hi, lo, nx)
	if !ok || ny > c.vy || ny < c.p.VY0 {
		return 0, 0, 0, ErrInvariant
	}
	return c.vy - ny, nx, ny, nil
}

// QuoteSell returns the quote paid for tokensIn. It can be 0 for dust.
func (c *Curve) QuoteSell(tokensIn uint64) (uint64, error) {
	out, _, _, err := c.quoteSell(tokensIn)
	return out, err
}

// Sell executes QuoteSell and updates the reserves.
func (c *Curve) Sell(tokensIn uint64) (uint64, error) {
	out, nx, ny, err := c.quoteSell(tokensIn)
	if err != nil {
		return 0, err
	}
	c.vx, c.vy = nx, ny
	return out, nil
}
