package g1

import (
	"math"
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

func (w *wrapped) Error() string { return "wrapped: " + w.err.Error() }

func (w *wrapped) Unwrap() error { return w.err }

var experiments = []func() string{
	func() string {
		var x int8 = 127
		x++
		return strconv.Itoa(int(x))
	},
	func() string {
		var u uint64
		u--
		return strconv.FormatUint(u, 10)
	},
	func() string {
		var x uint8 = 1
		n := 8
		x <<= n
		return strconv.Itoa(int(x))
	},
	func() string {
		return strconv.Itoa(strconv.IntSize) + " bits"
	},
	func() string {
		a, b := -7, 2
		return strconv.Itoa(a/b) + " " + strconv.Itoa(a%b)
	},
	func() string {
		a, b := 2.9, -2.9
		return strconv.Itoa(int(a)) + " " + strconv.Itoa(int(b))
	},
	func() string {
		return strconv.FormatFloat(0.1+0.2, 'g', -1, 64)
	},
	func() string {
		a, b := 0.1, 0.2
		return strconv.FormatFloat(a+b, 'g', -1, 64)
	},
	func() string {
		a, b := 1.0, 0.0
		return strconv.FormatFloat(a/b, 'g', -1, 64)
	},
	func() string {
		n := math.NaN()
		return strconv.FormatBool(n == n)
	},
	func() string {
		return strconv.FormatFloat(1.005, 'f', 2, 64)
	},
	func() string {
		n, _ := strconv.ParseInt("ff", 16, 64)
		return strconv.FormatInt(n, 10)
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
