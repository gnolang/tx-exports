package g7

import (
	"strconv"
	"time"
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
		return time.Date(2026, 12, 18, 1, 0, 0, 0, time.UTC).Format(time.RFC3339)
	},
	func() string {
		loc, err := time.LoadLocation("Asia/Kolkata")
		if err != nil {
			return "error: " + err.Error()
		}
		return time.Date(2026, 12, 18, 1, 0, 0, 0, time.UTC).In(loc).Format("15:04 MST")
	},
	func() string {
		a := time.Now()
		b := time.Now()
		return "second call later: " + strconv.FormatBool(b.After(a))
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
