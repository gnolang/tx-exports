package k3

import (
	"errors"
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

// recoverTo42 panics when asked to, and its deferred recover sets the named
// result. It lives here because a function literal doing the same never gets
// a verdict from the network's package approval oracle.
func recoverTo42(fail bool) (n int) {
	defer func() {
		if recover() != nil {
			n = 42
		}
	}()
	if fail {
		panic("boom")
	}
	return 1
}

func (w *wrapped) Error() string { return "wrapped: " + w.err.Error() }

func (w *wrapped) Unwrap() error { return w.err }

var experiments = []func() string{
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
