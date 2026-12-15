package samego

import (
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// An experiment is one Go habit, written once and run twice: by real Go
// (go/main.go, results in goresults.gno) and here, by the chain.
type experiment struct {
	id    string
	group string
	habit string // the Go habit, as a Go developer would say it
	note  string // what to know when the two answers differ
	run   func() string
}

func catch(f func() string) (out string) {
	defer func() {
		if r := recover(); r != nil {
			switch v := r.(type) {
			case error:
				out = "panic: " + v.Error()
			case string:
				out = "panic: " + v
			default:
				out = "panic: (other value)"
			}
		}
	}()
	return f()
}

var experiments = []experiment{
	{
		id: "map-order", group: "Maps and slices",
		habit: "Ranging over a map gives keys in no fixed order",
		note:  "Gno ranges over a map in insertion order, every time. That's what lets every validator compute the same result. Don't rely on either behaviour if your code must also run in Go.",
		run: func() string {
			seen := map[string]bool{}
			for i := 0; i < 50; i++ {
				m := map[string]int{}
				for _, k := range []string{"c", "a", "b", "e", "d"} {
					m[k] = 1
				}
				var order []string
				for k := range m {
					order = append(order, k)
				}
				seen[strings.Join(order, " ")] = true
			}
			if len(seen) == 1 {
				for k := range seen {
					return "same order every time: " + k
				}
			}
			return "order changes between loops"
		},
	},
	{
		id: "int8-overflow", group: "Numbers",
		habit: "Integers wrap around silently on overflow",
		run: func() string {
			var x int8 = 127
			x++
			return strconv.Itoa(int(x))
		},
	},
	{
		id: "int-size", group: "Numbers",
		habit: "int is 64 bits on a 64-bit machine",
		run:   func() string { return strconv.Itoa(strconv.IntSize) + " bits" },
	},
	{
		id: "float-const-sum", group: "Numbers",
		habit: "Constant arithmetic is exact: 0.1+0.2 written as constants is 0.3",
		run:   func() string { return strconv.FormatFloat(0.1+0.2, 'g', -1, 64) },
	},
	{
		id: "float-var-sum", group: "Numbers",
		habit: "float64 arithmetic rounds: 0.1+0.2 held in variables is not 0.3",
		run: func() string {
			a, b := 0.1, 0.2
			return strconv.FormatFloat(a+b, 'g', -1, 64)
		},
	},
	{
		id: "divide-by-zero", group: "Errors and panics",
		habit: "Integer division by zero panics, and recover catches it",
		note:  "Both panic and both recover. Only the error text differs, so match on the panic, never on its message.",
		run: func() string {
			return catch(func() string {
				a, b := 1, 0
				return strconv.Itoa(a / b)
			})
		},
	},
	{
		id: "nil-map-write", group: "Maps and slices",
		habit: "Writing to a nil map panics",
		note:  "Both panic. The message differs: Gno says \"uninitialized map index\". Make the map with make() before writing, as in Go.",
		run: func() string {
			return catch(func() string {
				var m map[string]int
				m["a"] = 1
				return "no panic"
			})
		},
	},
	{
		id: "append-alias", group: "Maps and slices",
		habit: "append reuses spare capacity, so two appends can share memory",
		run: func() string {
			a := make([]int, 3, 10)
			b := append(a, 1)
			c := append(a, 2)
			_ = c
			return strconv.Itoa(b[3])
		},
	},
	{
		id: "string-len", group: "Strings",
		habit: "len counts bytes, not characters",
		run: func() string {
			return strconv.Itoa(len("héllo")) + " bytes, " + strconv.Itoa(utf8.RuneCountInString("héllo")) + " runes"
		},
	},
	{
		id: "range-string", group: "Strings",
		habit: "Ranging over a string steps by rune, giving byte offsets",
		run: func() string {
			var idx []string
			for i := range "héllo" {
				idx = append(idx, strconv.Itoa(i))
			}
			return strings.Join(idx, " ")
		},
	},
	{
		id: "defer-order", group: "Errors and panics",
		habit: "Deferred calls run last-in, first-out",
		run: func() string {
			var out []string
			func() {
				for i := 1; i <= 3; i++ {
					defer func(n int) { out = append(out, strconv.Itoa(n)) }(i)
				}
			}()
			return strings.Join(out, " ")
		},
	},
	{
		id: "recover-named-return", group: "Errors and panics",
		habit: "A deferred recover can set a named result",
		run: func() string {
			f := func() (n int) {
				defer func() {
					if recover() != nil {
						n = 42
					}
				}()
				panic("boom")
			}
			return strconv.Itoa(f())
		},
	},
	{
		id: "loop-var-capture", group: "Functions",
		habit: "Each loop iteration gets its own variable (Go 1.22 and later)",
		run: func() string {
			var fs []func() int
			for i := 0; i < 3; i++ {
				fs = append(fs, func() int { return i })
			}
			var out []string
			for _, f := range fs {
				out = append(out, strconv.Itoa(f()))
			}
			return strings.Join(out, " ")
		},
	},
	{
		id: "nil-interface", group: "Types",
		habit: "An interface holding a nil pointer is not nil",
		run: func() string {
			type T struct{}
			var p *T
			var i interface{} = p
			return strconv.FormatBool(i != nil)
		},
	},
	{
		id: "array-copy", group: "Types",
		habit: "Arrays are values: assigning one copies it",
		run: func() string {
			a := [3]int{1, 2, 3}
			b := a
			b[0] = 9
			return strconv.Itoa(a[0])
		},
	},
	{
		id: "struct-equal", group: "Types",
		habit: "Structs with comparable fields compare with ==",
		run: func() string {
			type P struct{ X, Y int }
			return strconv.FormatBool(P{1, 2} == P{1, 2})
		},
	},
	{
		id: "sort-strings", group: "Strings",
		habit: "sort.Strings orders by byte value, capitals first",
		run: func() string {
			s := []string{"pear", "Apple", "fig"}
			sort.Strings(s)
			return strings.Join(s, " ")
		},
	},
	{
		id: "iota", group: "Types",
		habit: "iota counts up inside a const block",
		run: func() string {
			const (
				A = iota * 10
				B
				C
			)
			return strconv.Itoa(A) + " " + strconv.Itoa(B) + " " + strconv.Itoa(C)
		},
	},
	{
		id: "time-now-twice", group: "Time",
		habit: "time.Now reads the wall clock, so a later call returns a later time",
		note:  "On chain, time.Now is the block's time: every call in one transaction or page view returns the same instant, so validators agree. Go's version sleeps 2 ms between the calls; Gno has no time.Sleep.",
		run: func() string {
			a := time.Now()
			b := time.Now()
			return "second call later: " + strconv.FormatBool(b.After(a))
		},
	},
}
