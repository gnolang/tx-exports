package paperdesk

// Pure integer maths. No floating point is used anywhere in the realm:
// prices and cash are fixed-point micro-USD (1 USD = 1_000_000).

const (
	Micro     int64 = 1_000_000
	StartCash int64 = 100_000 * Micro // every player starts with 100,000 paper USD
	FeeBps    int64 = 5               // 0.05% simulated fee on each side
	// MaxPrice caps a posted price at 1,000,000 USD so that
	// (exit-entry)*1e6 can never overflow int64.
	MaxPrice int64 = 1_000_000 * Micro
	// MaxNotional caps one position at 1,000,000 USD so that
	// notional*returnPPM can never overflow int64.
	MaxNotional int64 = 1_000_000 * Micro
	// MaxJumpPPM rejects a single price update that moves more than 50%
	// from the previous point (fat-finger guard for feeders).
	MaxJumpPPM int64 = 500_000
	// JumpWindow is how long the jump guard stays armed after a price. If
	// feeders were down for longer than this, the market may really have
	// moved a lot, so the next price is accepted and the guard re-arms.
	JumpWindow int64 = 24 * 3600
	// DefaultMaxStale is how old (seconds) the latest price may be before
	// trading against it is refused.
	DefaultMaxStale int64 = 12 * 3600
)

const (
	Long  = 1
	Short = -1
)

// returnPPM returns (exit-entry)/entry in parts-per-million, truncated
// toward zero. entry must be > 0.
func returnPPM(entry, exit int64) int64 {
	return (exit - entry) * 1_000_000 / entry
}

// MaxReturnPPM clamps the return used for P&L at +100,000% (1000x) so the
// products below can never overflow int64. A loss is bounded by -100%.
const MaxReturnPPM int64 = 1_000_000_000

// pnl returns the profit or loss in micro-USD of a position of the given
// side (Long or Short) and notional. The loss is floored at -notional: a
// paper position can never lose more than its collateral.
//
// Overflow analysis: notional <= 1e12 micro-USD, so notional/Micro <= 1e6
// whole dollars; |return| <= 1e9 ppm after clamping, so every product is
// <= 1e15 (int64 max is ~9.2e18).
func pnl(side int, notional, entry, exit int64) int64 {
	r := returnPPM(entry, exit)
	if r > MaxReturnPPM {
		r = MaxReturnPPM
	}
	if r < -1_000_000 {
		r = -1_000_000
	}
	r *= int64(side)
	p := (notional/Micro)*r + (notional%Micro)*r/Micro
	if p < -notional {
		return -notional
	}
	return p
}

// fee returns the simulated trading fee in micro-USD for a notional.
func fee(notional int64) int64 {
	return notional * FeeBps / 10_000
}

// absPPM returns |a-b|/b in parts-per-million.
func absPPM(a, b int64) int64 {
	d := returnPPM(b, a)
	if d < 0 {
		return -d
	}
	return d
}
