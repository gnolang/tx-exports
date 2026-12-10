package lastcall

// Series is one listed product. A call spread K/L (K < L) pays
// min(max(S−K, 0), L−K) points at expiry; a put spread K/L (K > L) pays
// min(max(K−S, 0), K−L); a butterfly centered on K with wings at K ± w
// (L = K + w) pays max(w − |S−K|, 0): the calmer ALE, the more it pays.
type Series struct {
	ID         string // "C100-105@T0012": kind, K, L, expiry tick
	IsCall     bool
	IsFly      bool  // butterfly: "ALE stays calm"
	K, L       int64 // strike and cap (call) or floor (put), in points
	Expiry     int64 // tick index at which it settles
	OpenQty    int64 // contracts held by traders
	Settled    bool
	SettlePx   int64 // micro-ALE, set at settlement
	PayoutPer  int64 // ugnot per contract, set at settlement
	Refundable bool  // set by Abandon: holders get their premium back
}

// Width is the max payout of one contract, in points.
func (s *Series) Width() int64 {
	if s.IsCall || s.IsFly {
		return s.L - s.K
	}
	return s.K - s.L
}

// MaxPayout is the max payout of one contract, in ugnot.
func (s *Series) MaxPayout() int64 {
	return s.Width() * pointValue
}

// Position is what one trader holds in one series.
type Position struct {
	Owner     address
	SeriesID  string
	Qty       int64
	CostBasis int64 // ugnot paid for the contracts still held
}

// TraderStats tracks realized results: P&L = Received − Paid on closed
// contracts.
type TraderStats struct {
	Paid, Received int64
	Trades         int64
}

// TickRecord is the public trace of one bell: anyone can recompute Price
// from Reveal.
type TickRecord struct {
	Index      int64
	Height     int64
	Reveal     string
	U, Z       float64
	PriceMicro int64
	// The house's cumulative cash flows at this bell, for the House page.
	PremiumsIn, PaidOut int64
}
