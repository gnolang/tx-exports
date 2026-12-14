package settle

// exactGroups splits non-zero, zero-sum balances sorted by ID (at most
// MaxExactLimit of them; groups() enforces the cap) into the most disjoint
// zero-sum groups. Settling each with greedy gives the fewest transfers.
//
// Why it is optimal: draw the transfers as a graph. Each connected component
// is a group whose balances sum to zero, and a component of k people needs
// at least k-1 edges. So #transfers >= n - #groups, and the best we can do is
// n - (the most disjoint zero-sum groups). Settling each group of an optimal
// partition with greedy uses exactly k-1 transfers per group (greedy never
// uses more than k-1, and fewer would contradict the partition being
// maximal), which meets the bound.
//
// best[mask] is the most disjoint, non-empty zero-sum groups that fit inside
// mask, computed as
//
//	best[mask] = max over i in mask of best[mask without i] + (sum(mask) == 0)
//
// Walking back from the full set along choices that keep best[] optimal
// gives a chain of zero-sum masks; consecutive differences are the groups.
func exactGroups(nz []Balance) [][]Balance {
	n := len(nz)
	size := 1 << uint(n)
	sums := make([]int64, size)
	best := make([]int, size)
	for mask := 1; mask < size; mask++ {
		low := mask & -mask
		i := bitIndex(low)
		// Cannot overflow: groups() checked posSumFits.
		sums[mask] = sums[mask^low] + nz[i].Amount
		b := 0
		for m := mask; m != 0; m &= m - 1 {
			bit := m & -m
			if v := best[mask^bit]; v > b {
				b = v
			}
		}
		if sums[mask] == 0 {
			b++
		}
		best[mask] = b
	}

	// Recover the zero-sum chain, preferring the lowest index at each step
	// so the result is deterministic.
	groups := [][]Balance{}
	mask := size - 1
	lastZero := mask
	for mask != 0 {
		z := 0
		if sums[mask] == 0 {
			z = 1
		}
		for m := mask; m != 0; m &= m - 1 {
			bit := m & -m
			if best[mask^bit]+z == best[mask] {
				mask ^= bit
				break
			}
		}
		if sums[mask] == 0 {
			groups = append(groups, members(nz, lastZero^mask))
			lastZero = mask
		}
	}

	return groups
}

// members returns the balances whose bits are set in mask.
func members(nz []Balance, mask int) []Balance {
	out := []Balance{}
	for i := range nz {
		if mask&(1<<uint(i)) != 0 {
			out = append(out, nz[i])
		}
	}
	return out
}

// bitIndex returns the position of the single set bit in bit.
func bitIndex(bit int) int {
	i := 0
	for bit > 1 {
		bit >>= 1
		i++
	}
	return i
}
