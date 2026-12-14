package curve_v2

import "testing"

func TestDefaultParams(t *testing.T) {
	p := DefaultParams()
	if err := p.Validate(); err != nil {
		t.Fatalf("default params invalid: %v", err)
	}
	if p.TotalSupply() != 1_000_000_000_000_000 {
		t.Fatalf("supply %d", p.TotalSupply())
	}
	// Hand-checked with big integers: ceil(VX0*VY0/(VX0-CurveTokens)) - VY0.
	if got := p.TargetRaise(); got != 30_007_327 {
		t.Fatalf("target raise %d", got)
	}
	// The reserve product does not fit in 64 bits, which is the whole reason
	// for the 128-bit helpers.
	if hi, _ := mul(p.VX0, p.VY0); hi == 0 {
		t.Fatalf("expected a 128-bit product")
	}
}

func TestDefaultPriceShape(t *testing.T) {
	c := newDefault(t)
	const scale = 1_000_000_000_000 // ugnot per million tokens
	if got := c.SpotPrice(scale); got != 9_543 {
		t.Fatalf("start price %d", got)
	}
	// Drive the curve to the end and check the final price and the ratio.
	c.Buy(1_000_000_000_000)
	if !c.Complete() {
		t.Fatalf("curve should be complete")
	}
	end := c.SpotPrice(scale)
	if end != 147_426 {
		t.Fatalf("end price %d", end)
	}
	if end/9_543 != 15 {
		t.Fatalf("price should rise about 15x, got %dx", end/9_543)
	}
	// The pool opens about 1.8% above the final curve price.
	pool, err := NewPool(c.RealQuote(), c.Params().ReservedTokens, 30)
	if err != nil {
		t.Fatal(err)
	}
	pp := pool.SpotPrice(scale)
	if pp != 150_036 {
		t.Fatalf("pool price %d", pp)
	}
	if pp <= end || (pp-end)*100/end != 1 {
		t.Fatalf("pool should open about 1.8%% above the curve, curve %d pool %d", end, pp)
	}
}

func TestValidateRejects(t *testing.T) {
	good := DefaultParams()
	cases := map[string]func(p *Params){
		"zero vx":            func(p *Params) { p.VX0 = 0 },
		"zero vy":            func(p *Params) { p.VY0 = 0 },
		"zero curve tokens":  func(p *Params) { p.CurveTokens = 0 },
		"zero reserved":      func(p *Params) { p.ReservedTokens = 0 },
		"curve ge vx":        func(p *Params) { p.CurveTokens = p.VX0 },
		"curve gt vx":        func(p *Params) { p.CurveTokens = p.VX0 + 1 },
		"supply over int64":  func(p *Params) { p.ReservedTokens = 1 << 63 },
		"supply overflow":    func(p *Params) { p.ReservedTokens = maxUint64 },
		"fee too high":       func(p *Params) { p.FeeBps = MaxFeeBps + 1 },
		"pool fee too high":  func(p *Params) { p.PoolFeeBps = MaxFeeBps + 1 },
		"end quote overflow": func(p *Params) { p.VY0 = 1 << 62; p.CurveTokens = p.VX0 - 1 },
	}
	for name, mutate := range cases {
		p := good
		mutate(&p)
		if err := p.Validate(); err == nil {
			t.Fatalf("%s: expected error", name)
		}
		if _, err := NewCurve(p); err == nil {
			t.Fatalf("%s: NewCurve accepted bad params", name)
		}
	}
}
