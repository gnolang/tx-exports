package oracle

import "sort"

// point is one attester's price with the weight (stake) behind it.
type point struct {
	addr   string
	price  int64
	weight int64
	height int64 // block the sample was submitted at (not used by the median)
}

type byPrice []point

func (s byPrice) Len() int { return len(s) }
func (s byPrice) Less(i, j int) bool {
	if s[i].price != s[j].price {
		return s[i].price < s[j].price
	}
	return s[i].addr < s[j].addr
}
func (s byPrice) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

// weightedMedian returns the lower stake-weighted median: the smallest
// price at which the stake at or below it reaches half the total stake.
//
// Two properties matter:
//   - It always returns a price somebody actually submitted. There is no
//     (a+b)/2 midpoint, so there is nothing to overflow.
//   - Weight is stake, not head count. Splitting one stake across ten
//     wallets adds zero influence, so a Sybil attack buys nothing.
//
// Ties in price are ordered by address so the result is fully
// deterministic and anyone can recompute it off-chain.
func weightedMedian(pts []point) (int64, bool) {
	if len(pts) == 0 {
		return 0, false
	}
	sorted := make([]point, len(pts))
	copy(sorted, pts)
	sort.Sort(byPrice(sorted))
	var total int64
	for _, p := range sorted {
		total += p.weight
	}
	if total <= 0 {
		return 0, false
	}
	var cum int64
	for _, p := range sorted {
		cum += p.weight
		// cum*2 >= total, written so it cannot overflow: total and cum
		// are both bounded by maxAttesters * maxStake < 2^57.
		if cum >= total-cum {
			return p.price, true
		}
	}
	return sorted[len(sorted)-1].price, true
}

// withinBps reports whether |a-b| <= bps/10000 * ref, for positive
// prices, without ever multiplying a price by 10000 (the v2 overflow).
func withinBps(a, ref, bps int64) bool {
	if ref <= 0 || a <= 0 {
		return false
	}
	diff := a - ref
	if diff < 0 {
		diff = -diff
	}
	// ref*bps/10000 split so no intermediate exceeds int64:
	// ref/10000*bps <= maxPrice, and (ref%10000)*bps < 10^8.
	limit := ref/10000*bps + (ref%10000)*bps/10000
	return diff <= limit
}
