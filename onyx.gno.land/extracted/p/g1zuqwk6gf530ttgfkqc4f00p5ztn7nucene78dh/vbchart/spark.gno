package vbchart

var blocks = []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}

// MinMax returns the smallest and largest value. It returns 0, 0 for an
// empty slice.
func MinMax(values []int64) (lo, hi int64) {
	if len(values) == 0 {
		return 0, 0
	}
	lo, hi = values[0], values[0]
	for _, v := range values[1:] {
		if v < lo {
			lo = v
		}
		if v > hi {
			hi = v
		}
	}
	return lo, hi
}

// Spark renders values as a unicode sparkline, at most maxLen characters
// wide (the most recent values are kept). A flat series renders as a row
// of middle blocks.
func Spark(values []int64, maxLen int) string {
	if maxLen > 0 && len(values) > maxLen {
		values = values[len(values)-maxLen:]
	}
	if len(values) == 0 {
		return ""
	}
	lo, hi := MinMax(values)
	out := ""
	for _, v := range values {
		idx := 3
		if hi > lo {
			idx = int((v - lo) * 7 / (hi - lo))
		}
		out += blocks[idx]
	}
	return out
}
