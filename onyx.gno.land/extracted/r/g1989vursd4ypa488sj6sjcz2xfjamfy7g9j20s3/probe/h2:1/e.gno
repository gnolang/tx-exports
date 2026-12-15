package h2

import (
	"errors"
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
		_, err := strconv.Atoi("12a")
		return err.Error()
	},
	func() string {
		return catch(func() string {
			a, b := 1, 0
			return strconv.Itoa(a / b)
		})
	},
	func() string {
		return catch(func() string {
			s := []int{1, 2, 3}
			i := 5
			return strconv.Itoa(s[i])
		})
	},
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
	func() string {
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
	func() string {
		return strconv.FormatBool(errors.New("x") == errors.New("x"))
	},
	func() string {
		base := errors.New("not found")
		var err error = &wrapped{base}
		return strconv.FormatBool(errors.Is(err, base)) + ", " + err.Error()
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
