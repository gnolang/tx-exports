// Package iqr contributes a robust spread operator to LivingGraph's compute realm.
//
// It is an example of a method written as ordinary Gno code by its own author and deployed as its own realm.
// LivingGraph calls it as `x:iqr`. Gno hands it the series read-only, it keeps no state, and its source is
// public on chain, so every run that uses it can be replayed and inspected.
package iqr

import "gno.land/r/g1z9jymvxrar74mxa0xv5043a9ey6zld9yrpqg0e/compute"

// Name is the operator's name in programs, used as `x:iqr`.
const Name = "iqr"

func init(cur realm) {
	compute.RegisterOperator(cross(cur), Name, Spread, false)
}

// Spread returns the interquartile range in milli-units: the median of the upper half minus the median of the
// lower half of the sorted series. With an odd count the middle observation belongs to neither half.
func Spread(input []int64) int64 {
	n := len(input)
	if n < 2 {
		panic("iqr needs at least two observations")
	}
	sorted := make([]int64, n)
	copy(sorted, input)
	for i := 1; i < n; i++ {
		for j := i; j > 0 && sorted[j] < sorted[j-1]; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return middle(sorted[(n+1)/2:]) - middle(sorted[:n/2])
}

func middle(values []int64) int64 {
	n := len(values)
	if n%2 == 1 {
		return values[n/2]
	}
	return (values[n/2-1] + values[n/2]) / 2
}

func Render(path string) string {
	return "# Interquartile range operator\n\nA robust spread for LivingGraph methods, used as `x:iqr`. " +
		"It sorts a copy of the series and returns the upper-half median minus the lower-half median, in the data's unit.\n"
}
