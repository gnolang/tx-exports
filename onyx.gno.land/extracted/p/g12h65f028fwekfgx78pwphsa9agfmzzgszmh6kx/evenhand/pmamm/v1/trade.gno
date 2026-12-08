package pmamm

import "math"

const (
	SideYes = 0
	SideNo  = 1

	// Bound the integer domain so float conversion and reserve arithmetic are safe.
	MaxAmount int64 = 1_000_000_000_000
)

type Pool struct {
	X, Y int64
	L    float64
}

func NewPool(funding, priceBps int64) (Pool, int64, int64) {
	if funding <= 0 || funding > MaxAmount || priceBps < 100 || priceBps > 9900 {
		panic("invalid funding or starting price")
	}
	z := math.Sqrt2 * math.Erfinv(2*float64(priceBps)/10_000-1)
	liquidity := float64(funding) / ReqY(math.Abs(z), 1)
	pool := Pool{
		X: int64(math.Min(float64(funding), math.Ceil(ReqX(z, liquidity)))),
		Y: int64(math.Min(float64(funding), math.Ceil(ReqY(z, liquidity)))),
		L: liquidity,
	}
	return pool, funding - pool.X, funding - pool.Y
}

func orient(p Pool, side int) Pool {
	switch side {
	case SideYes:
		return p
	case SideNo:
		return Pool{X: p.Y, Y: p.X, L: p.L}
	default:
		panic("invalid side")
	}
}

func validatePool(p Pool) {
	if p.X < 0 || p.Y < 0 || p.X > MaxAmount || p.Y > MaxAmount ||
		!(p.L > 0 && p.L <= 3*float64(MaxAmount)) {
		panic("invalid pool")
	}
}

func validated(p Pool) Pool {
	validatePool(p)
	if Invariant(float64(p.X), float64(p.Y), p.L) > 0.000001 {
		panic("pool would leave the curve")
	}
	return p
}

// deltaCost keeps the existing rounding surplus in the pool. When both
// coordinates are positive, use Y(z) = L*z + X(z) to keep precision in the tail.
func deltaCost(p Pool, shares int64) float64 {
	diff := p.Y - p.X
	start := float64(diff) / p.L
	end := float64(diff+shares) / p.L
	if start >= 0 && end >= 0 {
		return float64(shares) + ReqX(end, p.L) - ReqX(start, p.L)
	}
	return ReqY(end, p.L) - ReqY(start, p.L)
}

func buyCost(p Pool, shares int64) int64 {
	return int64(math.Max(1, math.Min(float64(shares), math.Ceil(deltaCost(p, shares)))))
}

func QuoteBuy(p Pool, side int, shares int64) (int64, Pool) {
	validatePool(p)
	if shares <= 0 || shares > MaxAmount {
		panic("invalid share amount")
	}
	p = orient(p, side)
	cost := buyCost(p, shares)
	return cost, orient(validated(Pool{p.X + cost - shares, p.Y + cost, p.L}), side)
}

func QuoteSell(p Pool, side int, shares int64) (int64, Pool) {
	validatePool(p)
	if shares <= 0 || shares > MaxAmount {
		panic("invalid share amount")
	}
	p = orient(p, side)
	out := int64(math.Max(0, math.Min(float64(shares), math.Floor(-deltaCost(p, -shares)))))
	return out, orient(validated(Pool{p.X + shares - out, p.Y - out, p.L}), side)
}

// BuyWithBudget finds the greatest whole share count that fits the budget.
// The fixed integer range bounds the number of curve evaluations.
func BuyWithBudget(p Pool, side int, budget int64) (int64, int64, Pool) {
	validatePool(p)
	if budget <= 0 || budget > MaxAmount {
		panic("invalid budget")
	}
	oriented := orient(p, side)
	if budget > MaxAmount-oriented.Y {
		budget = MaxAmount - oriented.Y
	}
	high := budget + oriented.X
	if high > MaxAmount {
		high = MaxAmount
	}
	var low int64
	for low < high {
		mid := low + (high-low+1)/2
		cost := buyCost(oriented, mid)
		if cost <= budget && mid-cost <= oriented.X {
			low = mid
		} else {
			high = mid - 1
		}
	}
	if low == 0 {
		panic("trade too small")
	}
	cost, next := QuoteBuy(p, side, low)
	return low, cost, next
}
