package i2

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

type box struct{ n int }

type point struct{ X, Y int }

type outer struct{ counter }

func (w *wrapped) Error() string { return "wrapped: " + w.err.Error() }

func (w *wrapped) Unwrap() error { return w.err }

var experiments = []func() string{
	func() string {
		return catch(func() string {
			var p *box
			return strconv.Itoa(p.n)
		})
	},
	func() string {
		var out []string
		func() {
			for i := 1; i <= 3; i++ {
				defer func(n int) { out = append(out, strconv.Itoa(n)) }(i)
			}
		}()
		return strings.Join(out, " ")
	},
	func() string {
		out := ""
		func() {
			x := 1
			defer func(n int) { out = strconv.Itoa(n) }(x)
			x = 2
		}()
		return out
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
