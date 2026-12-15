package g6

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"math/rand"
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
		sum := sha256.Sum256([]byte("gno"))
		return hex.EncodeToString(sum[:8])
	},
	func() string {
		return base64.StdEncoding.EncodeToString([]byte("Same Go"))
	},
	func() string {
		r := rand.New(rand.NewPCG(1, 2))
		return strconv.Itoa(r.IntN(1000)) + " " + strconv.Itoa(r.IntN(1000))
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
