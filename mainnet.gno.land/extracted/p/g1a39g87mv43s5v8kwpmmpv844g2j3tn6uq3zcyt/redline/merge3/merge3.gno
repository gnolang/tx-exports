// Package merge3 implements a line-based three-way merge (diff3).
//
// Algorithm (Khanna, Kunal and Pierce, "A Formal Investigation of Diff3"):
//  1. diff base->ours and base->theirs with Myers; record for every base line
//     the matching line in ours (ma) and theirs (mb), or -1.
//  2. Walk the three files together. A run of base lines matched in both
//     files at the current offsets is a stable chunk, copied once.
//  3. Otherwise jump to the next base line matched in both files (the next
//     sync point). The three slices before it form an unstable chunk:
//     - ours == base   -> take theirs
//     - theirs == base -> take ours
//     - ours == theirs -> take ours (both sides made the same change)
//     - otherwise      -> conflict
//
// As in GNU diff3 and git, changes on adjacent lines conflict.
package merge3

import "gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/diff"

// Conflict markers written into the merged output (git diff3 style).
const (
	MarkOurs   = "<<<<<<< ours"
	MarkBase   = "||||||| base"
	MarkSep    = "======="
	MarkTheirs = ">>>>>>> theirs"
)

// Conflict describes one conflicting region. Start/End are the half-open
// line range in the merged output that the region occupies, markers
// included.
type Conflict struct {
	Start, End int
	BaseAt     int // 0-based line in base where the region starts
	Base       []string
	Ours       []string
	Theirs     []string
}

// Region is one chunk of the merge result.
type Region struct {
	Stable   bool
	Conflict bool
	Lines    []string // the resolved lines (empty for a conflict)
	Base     []string
	Ours     []string
	Theirs   []string
	BaseAt   int
}

// Merge merges ours and theirs relative to base. The merged output
// contains conflict markers for every conflict, so len(conflicts) == 0
// means the result is clean.
func Merge(base, ours, theirs []string) ([]string, []Conflict) {
	regions := Regions(base, ours, theirs)
	var out []string
	var conflicts []Conflict
	for _, r := range regions {
		if !r.Conflict {
			out = append(out, r.Lines...)
			continue
		}
		c := Conflict{Start: len(out), BaseAt: r.BaseAt, Base: r.Base, Ours: r.Ours, Theirs: r.Theirs}
		out = append(out, MarkOurs)
		out = append(out, r.Ours...)
		out = append(out, MarkBase)
		out = append(out, r.Base...)
		out = append(out, MarkSep)
		out = append(out, r.Theirs...)
		out = append(out, MarkTheirs)
		c.End = len(out)
		conflicts = append(conflicts, c)
	}
	return out, conflicts
}

// Regions returns the merge as a sequence of stable, resolved and
// conflicting regions.
func Regions(base, ours, theirs []string) []Region {
	ma := matches(len(base), diff.Myers(base, ours))
	mb := matches(len(base), diff.Myers(base, theirs))

	var regions []Region
	lb, lo, lt := 0, 0, 0
	for lb < len(base) || lo < len(ours) || lt < len(theirs) {
		// stable run
		k := 0
		for lb+k < len(base) && ma[lb+k] == lo+k && mb[lb+k] == lt+k {
			k++
		}
		if k > 0 {
			regions = append(regions, Region{Stable: true, Lines: base[lb : lb+k], BaseAt: lb})
			lb, lo, lt = lb+k, lo+k, lt+k
			continue
		}
		// next sync point: first base line >= lb matched in both
		j := lb
		for j < len(base) && (ma[j] < 0 || mb[j] < 0) {
			j++
		}
		eo, et := len(ours), len(theirs)
		if j < len(base) {
			eo, et = ma[j], mb[j]
		}
		b, o, t := base[lb:j], ours[lo:eo], theirs[lt:et]
		r := Region{Base: b, Ours: o, Theirs: t, BaseAt: lb}
		switch {
		case equal(o, b):
			r.Lines = t
		case equal(t, b):
			r.Lines = o
		case equal(o, t):
			r.Lines = o
		default:
			r.Conflict = true
		}
		regions = append(regions, r)
		lb, lo, lt = j, eo, et
	}
	return regions
}

func matches(n int, edits []diff.Edit) []int {
	m := make([]int, n)
	for i := range m {
		m[i] = -1
	}
	for _, e := range edits {
		if e.Op == diff.Equal {
			m[e.A] = e.B
		}
	}
	return m
}

func equal(a, b []string) bool {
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
