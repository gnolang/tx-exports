package ariadne

import "strings"

// parseVersion splits an import path into (family base, version).
//
//	gno.land/p/nt/avl/v1   -> ("gno.land/p/nt/avl", 1)
//	gno.land/p/nt/avl/v10  -> ("gno.land/p/nt/avl", 10)
//	gno.land/p/nt/avl/v0   -> ("gno.land/p/nt/avl", 0)
//	gno.land/p/nt/version  -> ("gno.land/p/nt/version", -1)   // "version" has no digit
//	gno.land/p/nt/avl      -> ("gno.land/p/nt/avl", -1)
//	strings                -> ("strings", -1)                 // stdlib
//
// Rule: the trailing segment must be exactly "v" followed by one or more
// ASCII digits — nothing else counts as a version suffix. Leading zeros
// are refused ("v01" is NOT a version); a bare "v" (no digits) is not.
func parseVersion(path string) (string, int) {
	i := strings.LastIndexByte(path, '/')
	if i < 0 {
		return path, -1
	}
	seg := path[i+1:]
	if len(seg) < 2 || seg[0] != 'v' {
		return path, -1
	}
	digits := seg[1:]
	// no leading zero unless the whole number is 0
	if len(digits) > 1 && digits[0] == '0' {
		return path, -1
	}
	n := 0
	for _, c := range digits {
		if c < '0' || c > '9' {
			return path, -1
		}
		n = n*10 + int(c-'0')
	}
	return path[:i], n
}

// isStdlib reports whether an import path belongs to the gno standard
// library. The spec's rule: stdlib imports have no dot in their first
// path segment. "strings", "strconv", "chain" are stdlib;
// "gno.land/..." is not.
func isStdlib(imp string) bool {
	i := strings.IndexByte(imp, '/')
	first := imp
	if i >= 0 {
		first = imp[:i]
	}
	return !strings.Contains(first, ".")
}

// insertSortedUnique inserts v into a sorted-ascending int slice,
// skipping the insert if v is already present. Returns the new slice.
func insertSortedUnique(xs []int, v int) []int {
	// binary search is fine here; slices stay small per family
	lo, hi := 0, len(xs)
	for lo < hi {
		mid := (lo + hi) / 2
		if xs[mid] < v {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(xs) && xs[lo] == v {
		return xs
	}
	out := make([]int, len(xs)+1)
	copy(out, xs[:lo])
	out[lo] = v
	copy(out[lo+1:], xs[lo:])
	return out
}
