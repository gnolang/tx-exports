package g3

import (
	"sort"
	"strconv"
	"strings"
	"unicode/utf8"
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
		return strconv.Itoa(len("héllo")) + " bytes, " + strconv.Itoa(utf8.RuneCountInString("héllo")) + " runes"
	},
	func() string {
		var idx []string
		for i := range "héllo" {
			idx = append(idx, strconv.Itoa(i))
		}
		return strings.Join(idx, " ")
	},
	func() string {
		for _, r := range "\xff" {
			return strconv.Itoa(int(r))
		}
		return "no rune"
	},
	func() string {
		s := "hello"
		b := []byte(s)
		b[0] = 'j'
		return s + " " + string(b)
	},
	func() string {
		return string(rune(9731))
	},
	func() string {
		return strconv.FormatBool("Z" < "a") + " " + strconv.FormatBool("apple" < "banana")
	},
	func() string {
		s := []string{"pear", "Apple", "fig"}
		sort.Strings(s)
		return strings.Join(s, " ")
	},
	func() string {
		return strings.ToUpper("straße")
	},
	func() string {
		return strconv.Itoa(len(strings.Fields(" a  b "))) + " " + strconv.Itoa(len(strings.Split(",a,", ",")))
	},
}

func Render(string) string {
	out := ""
	for _, f := range experiments {
		out += f() + "\n"
	}
	return out
}
