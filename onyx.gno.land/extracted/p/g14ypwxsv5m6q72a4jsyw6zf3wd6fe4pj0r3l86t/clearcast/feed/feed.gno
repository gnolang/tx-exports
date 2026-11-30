// Package feed holds the pure aggregation math behind r/clearcast/oracle:
// turning several attesters' submissions into one trusted reading.
package feed

import "sort"

// int64Slice implements sort.Interface. Gno's sort package doesn't ship
// the closure-based sort.Slice (see go-gno-compatibility), so sorting a
// plain []int64 goes through this instead of a one-line inline comparator.
type int64Slice []int64

func (s int64Slice) Len() int           { return len(s) }
func (s int64Slice) Less(i, j int) bool { return s[i] < s[j] }
func (s int64Slice) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

// Median returns the median of a set of fixed-point submissions. An empty
// slice returns (0, false) so callers can't mistake "no data" for a real
// zero price.
func Median(points []int64) (int64, bool) {
	n := len(points)
	if n == 0 {
		return 0, false
	}
	sorted := make([]int64, n)
	copy(sorted, points)
	sort.Sort(int64Slice(sorted))

	if n%2 == 1 {
		return sorted[n/2], true
	}
	return (sorted[n/2-1] + sorted[n/2]) / 2, true
}

// WithinDeviation reports whether candidate sits within maxDeviationBps
// (basis points, 10000 = 100%) of reference. The oracle realm calls this
// before accepting a submission, so one bad or stale attester can't swing
// the aggregate outside a sane band.
func WithinDeviation(candidate, reference, maxDeviationBps int64) bool {
	if reference == 0 {
		return true
	}
	diff := candidate - reference
	if diff < 0 {
		diff = -diff
	}
	return diff*10000 <= maxDeviationBps*abs64(reference)
}

func abs64(x int64) int64 {
	if x < 0 {
		return -x
	}
	return x
}
