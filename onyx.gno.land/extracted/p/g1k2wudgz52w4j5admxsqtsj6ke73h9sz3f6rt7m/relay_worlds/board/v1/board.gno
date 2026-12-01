// Package board ranks a pair inside one tier.
// More floors banked come first. The same floors rank by lower score blocks.
// The pair key ignores which wallet sat in which seat.
package board

// PairKey is the two wallets in address order, joined by "|".
func PairKey(a, b address) string {
	left, right := a.String(), b.String()
	if left > right {
		left, right = right, left
	}
	return left + "|" + right
}

// Better reports whether a result should rank above another.
// Equal results are not better, so a pair's first finish stays put.
func Better(floors int, score int64, otherFloors int, otherScore int64) bool {
	if floors != otherFloors {
		return floors > otherFloors
	}
	return score < otherScore
}

// Elapsed is the blocks from acceptance to the finish.
// Unknown acceptance contributes nothing. A same-block finish counts as one block.
func Elapsed(accepted, end int64, known bool) int64 {
	if !known {
		return 0
	}
	delta := end - accepted
	if delta < 1 {
		return 1
	}
	return delta
}

// Blocks is elapsed blocks plus miss and hint penalties.
func Blocks(elapsed int64, misses, missPenalty, hintSum int) int64 {
	return elapsed + int64(misses*missPenalty) + int64(hintSum)
}
