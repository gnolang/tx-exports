// Package split provides deterministic bill-splitting math for Gno realms.
//
// All functions are pure: no state, no imports beyond the standard
// library, and identical inputs always produce identical shares, which is
// what on-chain accounting needs. Amounts are int64 minor units (for
// example ugnot); the package never creates or destroys value: the shares
// returned always sum exactly to the input total.
package split

// MaxTotal bounds totals so total*weight can never overflow int64 when
// combined with MaxWeight (1e12 * 1e6 = 1e18 < 9.22e18).
const (
	MaxTotal  = 1000000000000
	MaxWeight = 1000000
)

// EqualShares splits total into n shares that differ by at most one unit.
// The remainder (total % n) is distributed one extra unit to each of the
// first remainder shares, so earlier participants absorb the rounding.
// Panics if n <= 0, total < 0, or total > MaxTotal.
func EqualShares(total int64, n int) []int64 {
	if n <= 0 {
		panic("split: n must be positive")
	}
	if total < 0 {
		panic("split: total must not be negative")
	}
	if total > MaxTotal {
		panic("split: total exceeds MaxTotal")
	}
	shares := make([]int64, n)
	base := total / int64(n)
	rem := total % int64(n)
	for i := 0; i < n; i++ {
		shares[i] = base
		if int64(i) < rem {
			shares[i]++
		}
	}
	return shares
}

// WeightedShares splits total proportionally to weights using the
// largest-remainder method: every share starts at floor(total*w/W), then
// the leftover units go one each to the shares with the largest fractional
// remainders, ties broken by lowest index. Zero-weight entries receive
// zero. Panics on empty weights, negative values, a zero weight sum, or
// inputs beyond MaxTotal/MaxWeight.
func WeightedShares(total int64, weights []int64) []int64 {
	if len(weights) == 0 {
		panic("split: weights must not be empty")
	}
	if total < 0 {
		panic("split: total must not be negative")
	}
	if total > MaxTotal {
		panic("split: total exceeds MaxTotal")
	}
	var wsum int64
	for _, w := range weights {
		if w < 0 {
			panic("split: weights must not be negative")
		}
		if w > MaxWeight {
			panic("split: weight exceeds MaxWeight")
		}
		wsum += w
	}
	if wsum == 0 {
		panic("split: weights must sum to more than zero")
	}
	shares := make([]int64, len(weights))
	remainders := make([]int64, len(weights))
	var allocated int64
	for i, w := range weights {
		num := total * w
		shares[i] = num / wsum
		remainders[i] = num % wsum
		allocated += shares[i]
	}
	// leftover < len(weights), so each pass settles one share.
	leftover := total - allocated
	for leftover > 0 {
		best := -1
		for i := range weights {
			if remainders[i] < 0 {
				continue
			}
			if best == -1 || remainders[i] > remainders[best] {
				best = i
			}
		}
		shares[best]++
		remainders[best] = -1
		leftover--
	}
	return shares
}

// Sum returns the sum of shares. It exists so callers and tests can assert
// the conservation invariant Sum(EqualShares(t, n)) == t.
func Sum(shares []int64) int64 {
	var s int64
	for _, v := range shares {
		s += v
	}
	return s
}
