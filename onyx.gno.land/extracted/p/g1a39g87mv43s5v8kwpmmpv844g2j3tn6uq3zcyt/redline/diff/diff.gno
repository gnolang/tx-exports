// Package diff computes line-level differences with the Myers O(ND)
// algorithm ("An O(ND) Difference Algorithm and Its Variations",
// E. Myers, 1986) and renders them as unified-diff hunks.
//
// Pipeline:
//  1. trim the common prefix and suffix (cheap, linear);
//  2. intern the remaining lines to small ints so the inner loop compares
//     ints instead of strings;
//  3. run the greedy forward Myers search, keeping one V snapshot per d
//     (O(D^2) ints), then backtrack to an edit script.
package diff

// Op is the kind of a single edit.
type Op uint8

const (
	Equal  Op = iota // line present in both a and b
	Delete           // line only in a
	Insert           // line only in b
)

func (o Op) String() string {
	switch o {
	case Equal:
		return " "
	case Delete:
		return "-"
	case Insert:
		return "+"
	}
	return "?"
}

// Edit is one line of an edit script. A is the 0-based index in a
// (-1 for Insert), B the 0-based index in b (-1 for Delete).
type Edit struct {
	Op   Op
	A, B int
	Text string
}

// SplitLines splits s on "\n". A trailing newline does not produce an
// empty final line; the empty string yields no lines.
//
// Gas: ranging over []byte(s) costs ~1,050 gas per byte on gno v1.8.1,
// against ~9,000 for strings.Split (Count + Index, two interpreted passes
// with string indexing). Measured in SPIKES.md "Phase 2 optimization".
func SplitLines(s string) []string {
	if s == "" {
		return nil
	}
	var out []string
	start := 0
	for i, c := range []byte(s) {
		if c == '\n' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	if start < len(s) {
		out = append(out, s[start:])
	}
	return out
}

// JoinLines is the inverse of SplitLines (adds a trailing newline when
// there is at least one line). Appends to one []byte: strings.Join costs
// ~33,000 gas per element in the VM, append ~2,000.
func JoinLines(lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	n := 0
	for _, l := range lines {
		n += len(l) + 1
	}
	b := make([]byte, 0, n)
	for _, l := range lines {
		b = append(b, l...)
		b = append(b, '\n')
	}
	return string(b)
}

// Myers returns a shortest edit script turning a into b.
func Myers(a, b []string) []Edit {
	n, m := len(a), len(b)
	pre := 0
	for pre < n && pre < m && a[pre] == b[pre] {
		pre++
	}
	suf := 0
	for suf < n-pre && suf < m-pre && a[n-1-suf] == b[m-1-suf] {
		suf++
	}

	edits := make([]Edit, 0, n+m-pre-suf)
	for i := 0; i < pre; i++ {
		edits = append(edits, Edit{Op: Equal, A: i, B: i, Text: a[i]})
	}

	ca, cb := a[pre:n-suf], b[pre:m-suf]
	ia, ib := intern(ca, cb)
	ops := myersOps(ia, ib)
	x, y := 0, 0
	for _, op := range ops {
		switch op {
		case Equal:
			edits = append(edits, Edit{Op: Equal, A: pre + x, B: pre + y, Text: ca[x]})
			x++
			y++
		case Delete:
			edits = append(edits, Edit{Op: Delete, A: pre + x, B: -1, Text: ca[x]})
			x++
		case Insert:
			edits = append(edits, Edit{Op: Insert, A: -1, B: pre + y, Text: cb[y]})
			y++
		}
	}

	for i := 0; i < suf; i++ {
		ai, bi := n-suf+i, m-suf+i
		edits = append(edits, Edit{Op: Equal, A: ai, B: bi, Text: a[ai]})
	}
	return edits
}

// intern maps every distinct line to a small int.
func intern(a, b []string) ([]int, []int) {
	ids := make(map[string]int, len(a)+len(b))
	ia := make([]int, len(a))
	for i, s := range a {
		id, ok := ids[s]
		if !ok {
			id = len(ids)
			ids[s] = id
		}
		ia[i] = id
	}
	ib := make([]int, len(b))
	for i, s := range b {
		id, ok := ids[s]
		if !ok {
			id = len(ids)
			ids[s] = id
		}
		ib[i] = id
	}
	return ia, ib
}

// myersOps returns the op sequence (forward order) for a -> b.
func myersOps(a, b []int) []Op {
	n, m := len(a), len(b)
	if n == 0 && m == 0 {
		return nil
	}
	if n == 0 {
		ops := make([]Op, m)
		for i := range ops {
			ops[i] = Insert
		}
		return ops
	}
	if m == 0 {
		ops := make([]Op, n)
		for i := range ops {
			ops[i] = Delete
		}
		return ops
	}

	max := n + m
	off := max
	v := make([]int, 2*max+2)
	trace := make([][]int, 0, 16)
	dEnd := -1

	for d := 0; d <= max && dEnd < 0; d++ {
		snap := make([]int, 2*d+1)
		copy(snap, v[off-d:off+d+1])
		trace = append(trace, snap)
		for k := -d; k <= d; k += 2 {
			var x int
			if k == -d || (k != d && v[off+k-1] < v[off+k+1]) {
				x = v[off+k+1]
			} else {
				x = v[off+k-1] + 1
			}
			y := x - k
			for x < n && y < m && a[x] == b[y] {
				x++
				y++
			}
			v[off+k] = x
			if x >= n && y >= m {
				dEnd = d
				break
			}
		}
	}

	// Backtrack from (n, m).
	rev := make([]Op, 0, n+m)
	x, y := n, m
	for d := dEnd; d > 0; d-- {
		vp := trace[d] // state after step d-1, indexed k+d
		k := x - y
		var pk int
		if k == -d || (k != d && vp[k-1+d] < vp[k+1+d]) {
			pk = k + 1
		} else {
			pk = k - 1
		}
		px := vp[pk+d]
		py := px - pk
		// snake back to the end of the previous edit
		for {
			if pk == k+1 {
				if x == px && y == py+1 {
					break
				}
			} else if x == px+1 && y == py {
				break
			}
			rev = append(rev, Equal)
			x--
			y--
		}
		if pk == k+1 {
			rev = append(rev, Insert)
		} else {
			rev = append(rev, Delete)
		}
		x, y = px, py
	}
	for x > 0 && y > 0 {
		rev = append(rev, Equal)
		x--
		y--
	}

	ops := make([]Op, len(rev))
	for i, op := range rev {
		ops[len(rev)-1-i] = op
	}
	return ops
}

// Stats counts inserted and deleted lines.
func Stats(edits []Edit) (ins, del int) {
	for _, e := range edits {
		switch e.Op {
		case Insert:
			ins++
		case Delete:
			del++
		}
	}
	return
}

// Apply rebuilds b from a and an edit script produced for (a, b).
func Apply(a []string, edits []Edit) []string {
	out := make([]string, 0, len(edits))
	for _, e := range edits {
		switch e.Op {
		case Equal:
			out = append(out, a[e.A])
		case Insert:
			out = append(out, e.Text)
		}
	}
	return out
}
