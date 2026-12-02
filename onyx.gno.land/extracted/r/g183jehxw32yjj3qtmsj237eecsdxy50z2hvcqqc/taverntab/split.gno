// Deterministic split math used by the TavernTab realm.
//
// The realm vendors this algorithm (instead of importing
// gno.land/p/sandirumput/split) so the realm deploys and tests standalone
// as a single module. The reusable extraction lives in p/split in the
// same repository and implements the identical algorithm; keep the two
// in sync. Shares always sum exactly to the total.
package taverntab

const (
	maxTotal  = 1000000000000
	maxWeight = 1000000
)

// equalShares splits total into n shares differing by at most one unit;
// the first (total % n) shares absorb one extra unit each.
func equalShares(total int64, n int) []int64 {
	if n <= 0 {
		panic("taverntab: participant count must be positive")
	}
	if total < 0 || total > maxTotal {
		panic("taverntab: amount out of range")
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

// weightedShares splits total proportionally to weights using the
// largest-remainder method, ties broken by lowest index.
func weightedShares(total int64, weights []int64) []int64 {
	if len(weights) == 0 {
		panic("taverntab: weights must not be empty")
	}
	if total < 0 || total > maxTotal {
		panic("taverntab: amount out of range")
	}
	var wsum int64
	for _, w := range weights {
		if w < 0 || w > maxWeight {
			panic("taverntab: weight out of range")
		}
		wsum += w
	}
	if wsum == 0 {
		panic("taverntab: weights must sum to more than zero")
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
