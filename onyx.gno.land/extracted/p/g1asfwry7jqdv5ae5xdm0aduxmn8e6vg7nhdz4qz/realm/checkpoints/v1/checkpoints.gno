// Package checkpoints records historical balances and voting power by block.
package checkpoints

type point struct {
	height int64
	value  int64
}

// History is stored by its consumer. Its zero value is an empty history.
type History struct {
	points []point
}

// Set records the value at height. Further writes at the same height replace
// that block's value. Writes to an earlier block are rejected.
func (h *History) Set(height, value int64) bool {
	if height <= 0 || value < 0 {
		return false
	}
	if n := len(h.points); n > 0 {
		last := &h.points[n-1]
		if height < last.height {
			return false
		}
		if height == last.height {
			last.value = value
			return true
		}
	}
	h.points = append(h.points, point{height: height, value: value})
	return true
}

// At returns the latest value recorded at or before height. A recorded zero
// balance is distinguished from a height before the first checkpoint.
func (h History) At(height int64) (int64, bool) {
	low, high := 0, len(h.points)
	for low < high {
		mid := low + (high-low)/2
		if h.points[mid].height <= height {
			low = mid + 1
		} else {
			high = mid
		}
	}
	if low == 0 {
		return 0, false
	}
	return h.points[low-1].value, true
}
