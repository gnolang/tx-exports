// Package sorts is example code for Gage: a plain merge sort.
package sorts

// Sort returns a new slice with the elements of xs in ascending order.
// It does not modify xs.
func Sort(xs []int64) []int64 {
	if len(xs) <= 1 {
		out := make([]int64, len(xs))
		copy(out, xs)
		return out
	}
	mid := len(xs) / 2
	return merge(Sort(xs[:mid]), Sort(xs[mid:]))
}

func merge(a, b []int64) []int64 {
	out := make([]int64, 0, len(a)+len(b))
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		if a[i] <= b[j] {
			out = append(out, a[i])
			i++
		} else {
			out = append(out, b[j])
			j++
		}
	}
	out = append(out, a[i:]...)
	return append(out, b[j:]...)
}
