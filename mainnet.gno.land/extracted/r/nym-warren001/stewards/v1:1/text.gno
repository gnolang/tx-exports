package stewards

import (
	"chain/markdown"
	"chain/runtime"
	"strings"
	"unicode"

	"gno.land/p/nym-warren001/kit/v1"
)

// Text checks and escaping. Interpreted loops cost a few thousand gas per
// byte on this VM, so the common case (plain ASCII) is tested natively with
// markdown.MatchCharsetN, as the world does (world/v1 world.gno and
// render.gno, whose unexported helpers these mirror).

// Character classes for markdown.MatchCharsetN: lo bit i is byte i (0-63),
// hi bit i is byte 64+i.
const (
	printLo uint64 = 0xffffffff00000000 // ' ' .. '?'
	printHi uint64 = 0x7fffffffffffffff // '@' .. '~'
	graphLo uint64 = 0xfffffffe00000000 // '!' .. '?'
	digitLo uint64 = 0x03ff000000000000 // '0' .. '9'
	lowerHi uint64 = 0x07fffffe00000000 // 'a' .. 'z'
	pathLo  uint64 = digitLo | 1<<'-' | 1<<'.' | 1<<'/'
	pathHi  uint64 = lowerHi | 1<<('_'-64)

	// Plain words: a letter, then letters, digits, space and , ; : ' " ? /
	// = % - . +, which mean nothing to gnoweb's markdown inside a line.
	letterHi uint64 = 0x07fffffe07fffffe // 'A'..'Z', 'a'..'z'
	textLo   uint64 = digitLo | 1<<' ' | 1<<'"' | 1<<'%' | 1<<'\'' | 1<<'+' | 1<<',' | 1<<'-' | 1<<'.' |
		1<<'/' | 1<<':' | 1<<';' | 1<<'=' | 1<<'?'
)

// checkReason cleans a proposal's reason, which is kept with the act: one
// line, no control or bidi characters, at most MaxReason bytes, with a
// letter or digit in it (a reason of invisible characters is no reason).
func checkReason(s string) string {
	if len(s) > MaxReason {
		panic("stewards: a reason is at most " + itoa(MaxReason) + " bytes")
	}
	if s == "" || s[0] == ' ' || s[len(s)-1] == ' ' || !markdown.MatchCharsetN(s, graphLo, printHi, printLo, printHi, 1, MaxReason) {
		s = kit.Clean(s, MaxReason)
	}
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return s
		}
	}
	panic("stewards: give a reason: what you checked, and why")
}

// checkPath refuses anything but a package path under prefix, with the
// shape the world accepts (world.SetPolicy, world.SetSuccessor): lower
// case, [a-z0-9_./-], at most 256 bytes, no empty segment.
func checkPath(path, prefix string) {
	if !strings.HasPrefix(path, prefix) || len(path) == len(prefix) ||
		!markdown.MatchCharsetN(path, pathLo, pathHi, pathLo, pathHi, 1, 256) ||
		strings.Contains(path, "//") || path[len(path)-1] == '/' {
		panic("stewards: " + quote(path) + " is not a realm path under " + prefix)
	}
}

// canonical reports whether a is a valid address spelled in lower case, the
// one way a wallet signs as it (address.IsValid also takes upper case).
func canonical(a address) bool {
	return a.IsValid() && markdown.MatchCharsetN(string(a), digitLo, lowerHi, digitLo, lowerHi, 1, len(a))
}

// field returns the value of the first "key":"..." in JSON the world wrote,
// for values that are paths or slugs (no escapes). The keys read are near
// the start; the value's end is found natively (run).
func field(js, key string) string {
	i := strings.Index(js, `"`+key+`":"`)
	if i < 0 {
		return ""
	}
	return run(js[i+len(key)+4:], pathLo, pathHi)
}

// run returns the longest prefix of s made of bytes of the class (lo, hi):
// a binary search of native matches instead of an interpreted scan.
func run(s string, lo, hi uint64) string {
	a, b := 0, len(s)
	for a < b {
		m := (a + b + 1) / 2
		if markdown.MatchCharsetN(s[:m], lo, hi, lo, hi, 1, m) {
			a = m
		} else {
			b = m - 1
		}
	}
	return s[:a]
}

// next splits off the first field of an act (record): its value, made of
// bytes of the class (lo, hi), and what follows the separator after it.
func next(e string, lo, hi uint64) (string, string) {
	v := run(e, lo, hi)
	return v, e[len(v)+len(sep):]
}

// quote shows a user's input in a message, cut short.
func quote(s string) string {
	if len(s) > 64 {
		s = s[:64] + "..."
	}
	return `"` + s + `"`
}

// itoa formats a non-negative number (strconv costs ~30k gas a call here).
func itoa(n int) string {
	s := ""
	for {
		s = string(rune('0'+n%10)) + s
		n /= 10
		if n == 0 {
			return s
		}
	}
}

// esc makes a steward's text safe to print in markdown as one line of
// literal text: inline punctuation backslash-escaped (no links, images,
// emphasis, HTML, math, mentions or table cells), bidi and zero-width
// characters dropped, control characters and line separators made spaces.
func esc(s string) string {
	if s == "" || markdown.MatchCharsetN(s, 0, letterHi, textLo, letterHi, 1, len(s)) {
		return s
	}
	s = markdown.EscapeInline(markdown.StripBidiAndZeroWidth(s))
	out, start := "", 0
	for i, r := range s {
		rep := ""
		switch {
		case r < ' ' || (r >= 0x7f && r < 0xa0) || r == 0x2028 || r == 0x2029:
			rep = " "
		case r == 0x061c || r == 0x180e || (r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) ||
			(r >= 0x2060 && r <= 0x2069) || r == 0xfeff:
			// dropped
		case r == '@' || r == '|': // markdown.EscapeInline escapes '$' (gno v1.9.0)
			rep = "\\" + string(r)
		default:
			continue
		}
		out += s[start:i] + rep
		start = i + len(string(r))
	}
	return out + s[start:]
}

// web is a package path's gnoweb path: "/r/nym-warren001/world/v1".
func web(path string) string {
	return strings.TrimPrefix(path, runtime.ChainDomain())
}

// short shows an address as g1abcd…wxyz.
func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
