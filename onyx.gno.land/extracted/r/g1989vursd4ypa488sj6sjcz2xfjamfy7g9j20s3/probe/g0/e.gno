package g0

import (
	"strconv"
	"strings"
)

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

type counter struct{ n int }

func (c counter) get() int { return c.n }

func (c *counter) inc() { c.n++ }

type wrapped struct{ err error }

func (w *wrapped) Error() string { return "wrapped: " + w.err.Error() }

func (w *wrapped) Unwrap() error { return w.err }

var experiments = []func() string{
	func() string {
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
	func() string {
		m := map[string]int{"a": 1}
		v, ok := m["b"]
		return strconv.Itoa(v) + " " + strconv.FormatBool(ok)
	},
	func() string {
		m := map[int]bool{1: true, 2: true, 3: true, 4: true}
		for k := range m {
			delete(m, k)
		}
		return strconv.Itoa(len(m)) + " left"
	},
	func() string {
		return catch(func() string {
			var m map[string]int
			m["a"] = 1
			return "no panic"
		})
	},
	func() string {
		m := map[string]int{}
		set := func(mm map[string]int) { mm["x"] = 7 }
		set(m)
		return strconv.Itoa(m["x"])
	},
	func() string {
		var s []int
		before := s == nil
		s = append(s, 1)
		return strconv.FormatBool(before) + " " + strconv.Itoa(len(s))
	},
	func() string {
		a := make([]int, 3, 10)
		b := append(a, 1)
		c := append(a, 2)
		_ = c
		return strconv.Itoa(b[3])
	},
	func() string {
		a := []int{1, 2, 3, 4}
		s := a[1:3]
		s[0] = 9
		return strconv.Itoa(a[1])
	},
	func() string {
		a := []int{1, 2, 3}
		s := a[0:1:1]
		s = append(s, 9)
		return strconv.Itoa(a[1]) + " " + strconv.Itoa(s[1])
	},
	func() string {
		s := make([]int, 1, 4)
		add := func(x []int) { x = append(x, 5) }
		add(s)
		return strconv.Itoa(len(s))
	},
	func() string {
		dst := make([]int, 2)
		return strconv.Itoa(copy(dst, []int{1, 2, 3, 4, 5}))
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
