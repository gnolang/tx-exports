package ariadne

import "testing"

func TestParseVersion(t *testing.T) {
	cases := []struct {
		in      string
		family  string
		version int
	}{
		{"gno.land/p/nt/avl/v0", "gno.land/p/nt/avl", 0},
		{"gno.land/p/nt/avl/v1", "gno.land/p/nt/avl", 1},
		{"gno.land/p/nt/avl/v10", "gno.land/p/nt/avl", 10},
		{"gno.land/p/nt/avl/v999", "gno.land/p/nt/avl", 999},
		// no version suffix
		{"gno.land/p/nt/avl", "gno.land/p/nt/avl", -1},
		// "version" is not "v<digits>"
		{"gno.land/p/nt/version", "gno.land/p/nt/version", -1},
		// bare "v" with no digits
		{"gno.land/p/nt/avl/v", "gno.land/p/nt/avl/v", -1},
		// leading zero on multi-digit is refused
		{"gno.land/p/nt/avl/v01", "gno.land/p/nt/avl/v01", -1},
		// non-digit after v
		{"gno.land/p/nt/avl/vx", "gno.land/p/nt/avl/vx", -1},
		// stdlib — no slash at all
		{"strings", "strings", -1},
		// single-segment "v1" has no slash — the whole string is the
		// family base and there's no version to extract
		{"v1", "v1", -1},
	}
	for _, c := range cases {
		fam, ver := parseVersion(c.in)
		if fam != c.family || ver != c.version {
			t.Errorf("parseVersion(%q) = (%q,%d), want (%q,%d)",
				c.in, fam, ver, c.family, c.version)
		}
	}
}

func TestIsStdlib(t *testing.T) {
	cases := []struct {
		in       string
		isStdlib bool
	}{
		{"strings", true},
		{"strconv", true},
		{"chain", true},
		{"testing", true},
		{"encoding/json", true},
		{"gno.land/p/nt/avl/v1", false},
		{"gno.land/r/demo/counter", false},
	}
	for _, c := range cases {
		if got := isStdlib(c.in); got != c.isStdlib {
			t.Errorf("isStdlib(%q) = %v, want %v", c.in, got, c.isStdlib)
		}
	}
}

func TestInsertSortedUnique(t *testing.T) {
	cases := []struct {
		xs   []int
		v    int
		want []int
	}{
		{nil, 1, []int{1}},
		{[]int{}, 1, []int{1}},
		{[]int{1}, 1, []int{1}},        // already present
		{[]int{1, 3}, 2, []int{1, 2, 3}}, // insert in middle
		{[]int{2, 3}, 1, []int{1, 2, 3}}, // insert at front
		{[]int{1, 2}, 3, []int{1, 2, 3}}, // insert at end
		{[]int{1, 2, 3}, 2, []int{1, 2, 3}},
	}
	for _, c := range cases {
		got := insertSortedUnique(c.xs, c.v)
		if len(got) != len(c.want) {
			t.Errorf("insertSortedUnique(%v, %d) = %v, want %v", c.xs, c.v, got, c.want)
			continue
		}
		for i := range got {
			if got[i] != c.want[i] {
				t.Errorf("insertSortedUnique(%v, %d) = %v, want %v", c.xs, c.v, got, c.want)
				break
			}
		}
	}
}
