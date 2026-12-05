package strikeladder

import "math"

// This file is the pure math of the realm: no state, no caller checks.

const (
	// Money has 4 decimals: 1 LADDER credit = 10_000 units.
	Unit = int64(10_000)
	// Every reserve stays below ReserveCap so that the constant-product
	// invariant (R_yes * R_no) always fits in an int64 (1e9 * 1e9 = 1e18).
	ReserveCap = int64(1_000_000_000)

	secondsPerYear = 365.0 * 24 * 3600
)

// NormCdf is the standard normal CDF.
func NormCdf(x float64) float64 {
	return 0.5 * math.Erfc(-x/math.Sqrt2)
}

// FairProbBps is the digital-option fair value of "price >= strike at expiry",
// in basis points: N(d2) with d2 = (ln(S/K) - sigma^2 T / 2) / (sigma sqrt(T)),
// zero drift. volBps is annualised volatility in bps (8000 = 80 %).
// The result is clamped to [200, 9800] so no rung is ever seeded at a
// price a market maker could not move.
func FairProbBps(spotCents, strikeCents, volBps, secondsLeft int64) int64 {
	if spotCents <= 0 || strikeCents <= 0 || volBps <= 0 {
		panic("fairvalue: spot, strike and vol must be positive")
	}
	if secondsLeft <= 0 {
		if spotCents >= strikeCents {
			return 9800
		}
		return 200
	}
	sigma := float64(volBps) / 10000.0
	t := float64(secondsLeft) / secondsPerYear
	sd := sigma * math.Sqrt(t)
	d2 := (math.Log(float64(spotCents)/float64(strikeCents)) - sigma*sigma*t/2) / sd
	p := int64(NormCdf(d2)*10000.0 + 0.5)
	if p < 200 {
		p = 200
	}
	if p > 9800 {
		p = 9800
	}
	return p
}

// SeedReserves returns the pool reserves (yes, no) for a market seeded with
// `liq` units of collateral at YES probability pBps. YES price in a
// fixed-product pool is no/(yes+no), so no = p*S and yes = (1-p)*S, scaled so
// the larger reserve equals liq. The creator keeps the leftover shares of
// the other side (liq - reserve), so total shares of each side == liq == the
// collateral locked: the market is exactly solvent.
func SeedReserves(liq, pBps int64) (yes, no int64) {
	if pBps < 1 || pBps > 9999 {
		panic("seed: probability must be in 1..9999 bps")
	}
	if pBps <= 5000 {
		yes = liq
		no = liq * pBps / (10000 - pBps)
	} else {
		no = liq
		yes = liq * (10000 - pBps) / pBps
	}
	return yes, no
}

// PriceYesBps is the pool's marginal YES price in bps: no/(yes+no).
func PriceYesBps(yes, no int64) int64 {
	if yes+no == 0 {
		return 0
	}
	return no * 10000 / (yes + no)
}

// QuoteBuy returns how many outcome shares a buyer gets for `amount` units
// of collateral, and the new reserves. The pool mints `amount` complete sets,
// keeps the invariant by handing back the side the buyer wants.
// buyYes selects the side.
func QuoteBuy(yes, no, amount int64, buyYes bool) (shares, newYes, newNo int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	k := yes * no
	if buyYes {
		newNo = no + amount
		newYes = ceilDiv(k, newNo)
		if newNo > ReserveCap {
			panic("market capacity reached")
		}
		shares = amount + yes - newYes
		return shares, newYes, newNo
	}
	newYes = yes + amount
	newNo = ceilDiv(k, newYes)
	if newYes > ReserveCap {
		panic("market capacity reached")
	}
	shares = amount + no - newNo
	return shares, newYes, newNo
}

// QuoteSell returns the collateral a seller receives for `shares` outcome
// shares and the new reserves. The pool takes the shares, then burns x
// complete sets to pay x collateral, with x solved so that
// (A - x)(B - x) = k where A,B are the reserves after receiving the shares.
// The result is rounded down (in the pool's favour) and re-verified.
func QuoteSell(yes, no, shares int64, sellYes bool) (payout, newYes, newNo int64) {
	if shares <= 0 {
		panic("shares must be positive")
	}
	k := yes * no
	a, b := yes, no
	if sellYes {
		a += shares
	} else {
		b += shares
	}
	if a > ReserveCap*2 || b > ReserveCap*2 {
		panic("trade too large")
	}
	sum := float64(a) + float64(b)
	disc := sum*sum - 4.0*(float64(a)*float64(b)-float64(k))
	if disc < 0 {
		disc = 0
	}
	x := int64((sum - math.Sqrt(disc)) / 2.0)
	if x < 0 {
		x = 0
	}
	// Float error guard: make sure the invariant holds, rounding in the pool's favour.
	for x > 0 && ((a-x) <= 0 || (b-x) <= 0 || (a-x)*(b-x) < k) {
		x--
	}
	if x <= 0 {
		panic("trade too small")
	}
	return x, a - x, b - x
}

func ceilDiv(n, d int64) int64 {
	return (n + d - 1) / d
}
