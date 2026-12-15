package g4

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
	func() string {
		next := func() func() int {
			n := 0
			return func() int { n++; return n }
		}()
		next()
		next()
		return strconv.Itoa(next())
	},
	func() string {
		c := counter{n: 1}
		f := c.get
		c.n = 2
		return strconv.Itoa(f())
	},
	func() string {
		c := counter{n: 1}
		c.inc()
		return strconv.Itoa(c.n)
	},
	func() string {
		sum := func(xs ...int) int {
			t := 0
			for _, x := range xs {
				t += x
			}
			return t
		}
		return strconv.Itoa(sum([]int{1, 2, 3}...))
	},
	func() string {
		out := ""
		switch 1 {
		case 1:
			out += "one "
			fallthrough
		case 2:
			out += "two "
		case 3:
			out += "three"
		}
		return strings.TrimSpace(out)
	},
	func() string {
		n := 0
		outer:
		for i := 0; i < 3; i++ {
			for j := 0; j < 3; j++ {
				if j == 1 {
					break outer
				}
				n++
			}
		}
		return strconv.Itoa(n)
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
