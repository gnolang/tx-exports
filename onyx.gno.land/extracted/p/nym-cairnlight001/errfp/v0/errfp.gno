// Package errfp turns raw Gno toolchain output into text that stays the same
// across machines, so the same mistake always maps to the same fingerprint.
//
// It removes what varies (file names, line and column numbers, home
// directories, addresses, memory pointers, durations, numbers, quoted values)
// and what is only noise (download messages, pass/fail summaries, stack
// traces), and keeps what identifies the error: the message itself.
//
// This file is written to compile under Gno as well as Go: it imports only
// strings and crypto/sha256, and avoids regexp and fmt on purpose.
package errfp

import (
	"crypto/sha256"
	"strings"
)

// Normalize returns the normalized error lines of text joined by newlines.
func Normalize(text string) string {
	return strings.Join(Lines(text), "\n")
}

// Primary returns the first normalized error line, or "" when text holds none.
// It stops reading at that line, which matters on-chain where every byte costs gas.
func Primary(text string) string {
	ls := lines(text, 1)
	if len(ls) == 0 {
		return ""
	}
	return ls[0]
}

// Hash returns a short stable identifier (12 hex characters) for s.
func Hash(s string) string {
	sum := sha256.Sum256([]byte(s))
	const digits = "0123456789abcdef"
	out := make([]byte, 0, 12)
	for _, b := range sum[:6] {
		out = append(out, digits[b>>4], digits[b&0x0f])
	}
	return string(out)
}

// Lines returns the normalized error lines of text, noise removed, in order.
func Lines(text string) []string {
	return lines(text, 0)
}

// lines is Lines with an optional cap: with limit > 0 it returns as soon as it
// has that many lines instead of reading the rest of text. The text is walked
// in place rather than split up front, so a cap also saves the splitting.
func lines(text string, limit int) []string {
	var out []string
	inStack := false
	rest := text
	for {
		var raw string
		last := false
		if i := strings.IndexByte(rest, '\n'); i >= 0 {
			raw, rest = rest[:i], rest[i+1:]
		} else {
			raw, last = rest, true
		}
		line := strings.TrimRight(raw, " \t\r")
		switch {
		case line == "":
			inStack = false // a blank line ends a Gno "Stacktrace:" block
		case strings.HasPrefix(line, "goroutine ") && strings.Contains(line, "["):
			// A Go runtime crash prints "goroutine N [running]:" and then only
			// frames. Nothing after it identifies the error.
			return out
		case inStack:
			// still inside a stack trace
		case line == "Stacktrace:":
			inStack = true
		case isNoise(line):
		default:
			if n := normalizeLine(line); n != "" {
				out = append(out, n)
				if limit > 0 && len(out) >= limit {
					return out
				}
			}
		}
		if last {
			return out
		}
	}
}

// isNoise reports lines that carry no information about the error itself.
func isNoise(line string) bool {
	switch line {
	case "FAIL", "PASS":
		return true
	}
	for _, p := range []string{
		"gno: downloading ", // network preamble, depends on the cache
		"FAIL:",             // "FAIL: 0 build errors, 1 test errors"
		"FAIL ", "FAIL\t",   // "FAIL    . 	1.18s"
		"ok ", "ok\t", "? ", "?\t",
		"=== RUN", "--- PASS", "--- GAS", "--- SKIP",
		"failed: \"", // repeats the test name already on the "--- FAIL" line
	} {
		if strings.HasPrefix(line, p) {
			return true
		}
	}
	return false
}

type kind int

const (
	kWord kind = iota
	kFile
	kPkgPath
	kStdlib
	kPath
	kHex
	kAddr
	kDur
	kNum
)

func normalizeLine(s string) string {
	s = strings.TrimSuffix(s, " [recovered, repanicked]")
	var b strings.Builder
	inPrefix := true // still inside a leading "file:line:col:" location
	n := len(s)
	for i := 0; i < n; {
		c := s[i]

		if c == '"' { // quoted value: user-specific, collapse it
			j := i + 1
			for j < n && s[j] != '"' {
				if s[j] == '\\' && j+1 < n {
					j++
				}
				j++
			}
			if j < n {
				b.WriteString("<str>")
				i = j + 1
				inPrefix = false
				continue
			}
			b.WriteByte(c)
			i++
			inPrefix = false
			continue
		}

		drive := isDriveStart(s, i)
		if !drive && !isWordByte(c) {
			b.WriteByte(c)
			i++
			if c != ' ' {
				inPrefix = false
			}
			continue
		}

		j := i
		for j < n && (isWordByte(s[j]) || drive && (s[j] == '\\' || s[j] == ':' && j == i+1)) {
			j++
		}
		tok := s[i:j]
		if drive {
			// C:\work\x.gno is the same place as /work/x.gno
			tok = strings.ReplaceAll(tok, "\\", "/")
		}
		trail := 0 // sentence punctuation stuck to the token
		for len(tok) > 1 && tok[len(tok)-1] == '.' {
			tok = tok[:len(tok)-1]
			trail++
		}
		end := i + len(tok)
		k := classify(tok)
		// "<stdlibs>/std" must survive a second pass: the "/std" right after a
		// placeholder is the tail of that placeholder, not a new absolute path.
		if i > 0 && s[i-1] == '>' && tok[0] == '/' {
			k = kWord
		}

		if k == kFile || k == kPkgPath || k == kPath || k == kStdlib {
			// swallow ":line", ":col" and "-col" position suffixes
			for end < n {
				if (s[end] == ':' || s[end] == '-') && end+1 < n && isDigit(s[end+1]) {
					end++
					for end < n && isDigit(s[end]) {
						end++
					}
					continue
				}
				break
			}
			// "location: message": the location is dropped entirely
			if inPrefix && end < n && s[end] == ':' {
				end++
				for end < n && s[end] == ' ' {
					end++
				}
				i = end
				continue
			}
		}

		switch k {
		case kFile:
			b.WriteString("<file>")
		case kPkgPath:
			b.WriteString("<pkgpath>")
		case kStdlib:
			b.WriteString("<stdlibs>/")
			b.WriteString(tok[strings.Index(tok, "/stdlibs/")+len("/stdlibs/"):])
		case kPath:
			b.WriteString("<path>")
		case kHex:
			b.WriteString("<hex>")
		case kAddr:
			b.WriteString("<addr>")
		case kDur:
			b.WriteString("<dur>")
		case kNum:
			writeDigitsAsN(&b, tok)
		default:
			b.WriteString(tok)
		}
		for t := 0; t < trail; t++ {
			b.WriteByte('.')
		}
		i = end + trail
		inPrefix = false
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

// isDriveStart reports a Windows drive path (C:/ or C:\) beginning at s[i].
func isDriveStart(s string, i int) bool {
	if i+2 >= len(s) || !(s[i] >= 'a' && s[i] <= 'z' || s[i] >= 'A' && s[i] <= 'Z') || s[i+1] != ':' {
		return false
	}
	if i > 0 && isWordByte(s[i-1]) {
		return false // the end of a longer word, not a drive letter
	}
	return s[i+2] == '/' || s[i+2] == '\\'
}

func classify(tok string) kind {
	switch {
	case len(tok) > 2 && tok[1] == ':' && tok[2] == '/' && !strings.HasSuffix(tok, ".gno") && !strings.HasSuffix(tok, ".go") && !strings.Contains(tok, "/stdlibs/"):
		return kPath
	case strings.HasSuffix(tok, ".gno") || strings.HasSuffix(tok, ".go"):
		return kFile
	case strings.HasPrefix(tok, "gno.land/") || strings.HasPrefix(tok, "github.com/") || strings.HasPrefix(tok, "golang.org/"):
		return kPkgPath
	case strings.Contains(tok, "/stdlibs/"):
		return kStdlib
	case (tok[0] == '/' || tok[0] == '$' || tok[0] == '~') && strings.Contains(tok, "/"):
		return kPath
	case strings.HasPrefix(tok, "0x") && len(tok) > 2 && allHex(tok[2:]):
		return kHex
	case len(tok) == 40 && strings.HasPrefix(tok, "g1") && allLowerAlnum(tok):
		return kAddr
	case isDuration(tok):
		return kDur
	case isDigit(tok[0]) && allDigitsDots(tok):
		return kNum
	}
	return kWord
}

func isWordByte(c byte) bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || isDigit(c) ||
		c == '_' || c == '-' || c == '.' || c == '/' || c == '$' || c == '~' || c == '@' || c == '+'
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func allHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(isDigit(c) || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return len(s) > 0
}

func allLowerAlnum(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(isDigit(c) || c >= 'a' && c <= 'z') {
			return false
		}
	}
	return true
}

func allDigitsDots(s string) bool {
	for i := 0; i < len(s); i++ {
		if !(isDigit(s[i]) || s[i] == '.') {
			return false
		}
	}
	return true
}

// isDuration matches things like 0.00s, 1.18s, 250ms.
func isDuration(tok string) bool {
	body := tok
	switch {
	case strings.HasSuffix(tok, "ms"):
		body = tok[:len(tok)-2]
	case strings.HasSuffix(tok, "s"):
		body = tok[:len(tok)-1]
	default:
		return false
	}
	return len(body) > 0 && isDigit(body[0]) && allDigitsDots(body)
}

// writeDigitsAsN writes tok with every run of digits replaced by <n>.
func writeDigitsAsN(b *strings.Builder, tok string) {
	for i := 0; i < len(tok); {
		if isDigit(tok[i]) {
			for i < len(tok) && isDigit(tok[i]) {
				i++
			}
			b.WriteString("<n>")
			continue
		}
		b.WriteByte(tok[i])
		i++
	}
}
