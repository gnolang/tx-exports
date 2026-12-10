// Package quicksort is example code for Gage. It contains a deliberate bug
// so that the Gage demo can show a real break. Do not use it.
package quicksort

// Sort returns the elements of xs in ascending order.
func Sort(xs []int64) []int64 {
	if len(xs) <= 1 {
		out := make([]int64, len(xs))
		copy(out, xs)
		return out
	}
	pivot := xs[len(xs)/2]
	var less, more []int64
	for _, x := range xs {
		if x < pivot {
			less = append(less, x)
		}
		if x > pivot {
			more = append(more, x)
		}
	}
	out := append(Sort(less), pivot)
	return append(out, Sort(more)...)
}
