package curve_v2

// Params describes one launch. Use DefaultParams for the standard shape.
type Params struct {
	VX0            uint64 // initial virtual token reserve
	VY0            uint64 // initial virtual quote reserve (ugnot)
	CurveTokens    uint64 // tokens sold along the curve
	ReservedTokens uint64 // tokens set aside for the pool at graduation
	FeeBps         uint64 // fee on curve trades, taken by the realm
	PoolFeeBps     uint64 // fee on pool trades, kept in the pool
}

// DefaultParams is the standard launch: 1,000,000,000 tokens with 6 decimals,
// 800M sold on the curve and 200M reserved for the pool. The raise is about
// 30 GNOT and the price rises about 15 times along the curve.
func DefaultParams() Params {
	return Params{
		VX0:            1_073_000_000_000_000, // 1.073e15 units
		VY0:            10_240_000,            // 10.24 GNOT
		CurveTokens:    800_000_000_000_000,   // 800M tokens
		ReservedTokens: 200_000_000_000_000,   // 200M tokens
		FeeBps:         100,                   // 1%
		PoolFeeBps:     30,                    // 0.3%
	}
}

// TotalSupply is the full supply minted for a launch.
func (p Params) TotalSupply() uint64 { return p.CurveTokens + p.ReservedTokens }

func (p Params) vxEnd() uint64 { return p.VX0 - p.CurveTokens }

// endQuote returns the virtual quote reserve when the curve is complete.
func (p Params) endQuote() (uint64, bool) {
	hi, lo := mul(p.VX0, p.VY0)
	return ceilDiv128(hi, lo, p.vxEnd())
}

// Validate checks that the numbers describe a launch that can run to the end
// without overflowing.
func (p Params) Validate() error {
	if p.VX0 == 0 || p.VY0 == 0 || p.CurveTokens == 0 || p.ReservedTokens == 0 {
		return ErrBadParams
	}
	if p.CurveTokens >= p.VX0 {
		return ErrBadParams
	}
	total, ok := add(p.CurveTokens, p.ReservedTokens)
	if !ok || total > maxInt64 {
		return ErrBadParams
	}
	if p.FeeBps > MaxFeeBps || p.PoolFeeBps > MaxFeeBps {
		return ErrBadParams
	}
	vyEnd, ok := p.endQuote()
	if !ok || vyEnd > maxInt64 || vyEnd <= p.VY0 {
		return ErrBadParams
	}
	return nil
}

// TargetRaise is the quote collected when the curve completes. It is only
// meaningful for params that pass Validate.
func (p Params) TargetRaise() uint64 {
	vyEnd, ok := p.endQuote()
	if !ok || vyEnd < p.VY0 {
		return 0
	}
	return vyEnd - p.VY0
}
