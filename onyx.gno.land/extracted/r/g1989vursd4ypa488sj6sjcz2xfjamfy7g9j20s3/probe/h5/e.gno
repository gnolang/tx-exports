package h5

import (
	"strconv"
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
		var p *box
		var i interface{} = p
		return strconv.FormatBool(i != nil)
	},
	func() string {
		var i interface{} = "text"
		n, ok := i.(int)
		return strconv.Itoa(n) + " " + strconv.FormatBool(ok)
	},
	func() string {
		var a, b interface{} = 3, 3
		var c interface{} = int64(3)
		return strconv.FormatBool(a == b) + " " + strconv.FormatBool(a == c)
	},
	func() string {
		o := outer{counter{n: 4}}
		return strconv.Itoa(o.get())
	},
	func() string {
		a := [3]int{1, 2, 3}
		b := a
		b[0] = 9
		return strconv.Itoa(a[0])
	},
	func() string {
		a := point{X: 1}
		b := a
		b.X = 2
		return strconv.Itoa(a.X)
	},
	func() string {
		return strconv.FormatBool(point{1, 2} == point{1, 2})
	},
	func() string {
		m := map[point]string{{1, 2}: "found"}
		return m[point{1, 2}]
	},
	func() string {
		const (
			A = iota * 10
			B
			C
		)
		return strconv.Itoa(A) + " " + strconv.Itoa(B) + " " + strconv.Itoa(C)
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
