// Package wordlist holds the accepted answer words as one sorted constant.
package wordlist

// Has reports whether w is an accepted word. Lowercase ASCII only.
//
// It binary searches the byte range of list. lo and hi are always line
// starts, so each probe backs up to the start of the line it landed in.
// list begins with a newline, so that backing up never leaves the string.
func Has(w string) bool {
	if w == "" {
		return false
	}
	lo, hi := 1, len(list)
	for lo < hi {
		s := (lo + hi) / 2
		for list[s-1] != '\n' {
			s--
		}
		e := s
		for list[e] != '\n' {
			e++
		}
		switch line := list[s:e]; {
		case line == w:
			return true
		case line < w:
			lo = e + 1
		default:
			hi = s
		}
	}
	return false
}

// Len returns the number of accepted words.
func Len() int { return count }

// Each calls f with every accepted word in sorted order until f returns true.
func Each(f func(w string) bool) {
	for s := 1; s < len(list); {
		e := s
		for list[e] != '\n' {
			e++
		}
		if f(list[s:e]) {
			return
		}
		s = e + 1
	}
}
