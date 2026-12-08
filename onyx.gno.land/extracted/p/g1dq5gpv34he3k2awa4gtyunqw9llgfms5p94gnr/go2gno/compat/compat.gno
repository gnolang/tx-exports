// Package compat supplies concrete, deterministic equivalents of modern Go helpers.
package compat

func MinInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
func MaxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
func ClampInt(v, lo, hi int) int { return MinInt(MaxInt(v, lo), hi) }
func MinString(a, b string) string {
	if a < b {
		return a
	}
	return b
}
func MaxString(a, b string) string {
	if a > b {
		return a
	}
	return b
}
func ClearInts(values []int) {
	for i := range values {
		values[i] = 0
	}
}
func ClearStringInt(values map[string]int) {
	for k := range values {
		delete(values, k)
	}
}
func CloneInts(values []int) []int {
	if values == nil {
		return nil
	}
	out := make([]int, len(values))
	copy(out, values)
	return out
}
func ContainsInt(values []int, target int) bool {
	for _, v := range values {
		if v == target {
			return true
		}
	}
	return false
}
func ReverseInts(values []int) {
	for i, j := 0, len(values)-1; i < j; i, j = i+1, j-1 {
		values[i], values[j] = values[j], values[i]
	}
}
func CloneStringInt(values map[string]int) map[string]int {
	if values == nil {
		return nil
	}
	out := make(map[string]int, len(values))
	for k, v := range values {
		out[k] = v
	}
	return out
}
func EqualInts(a, b []int) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
