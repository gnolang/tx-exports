package dkim

import (
	"errors"
	"strings"
)

// CanonicalizeHeader applies RFC 6376 §3.4.1 (simple) or §3.4.2 (relaxed) header canonicalization.
func CanonicalizeHeader(h Header, mode string) string {
	if mode == "simple" {
		return h.RawLine
	}
	// Relaxed (RFC 6376 §3.4.2):
	// 1. Lowercase header field name, strip WSP around ':'
	// 2. Unfold CRLF+WSP
	// 3. Collapse runs of WSP (SP / HTAB) to single SP
	// 4. Strip leading and trailing WSP from value
	val := strings.ReplaceAll(h.RawValue, "\r\n", "")
	var sb strings.Builder
	sb.Grow(len(h.Lower) + 1 + len(val))
	sb.WriteString(h.Lower)
	sb.WriteByte(':')

	inWSP := false
	started := false
	for i := 0; i < len(val); i++ {
		c := val[i]
		if c == ' ' || c == '\t' {
			if started {
				inWSP = true
			}
			continue
		}
		if inWSP {
			sb.WriteByte(' ')
			inWSP = false
		}
		started = true
		sb.WriteByte(c)
	}
	return sb.String()
}

// CanonicalizeBody applies RFC 6376 §3.4.3 (simple) or §3.4.4 (relaxed) body canonicalization.
func CanonicalizeBody(body string, mode string) string {
	norm := normalizeCRLF(body)
	if mode == "simple" {
		if norm == "" {
			return "\r\n"
		}
		// Strip trailing empty lines (\r\n), leaving a single trailing \r\n
		for strings.HasSuffix(norm, "\r\n\r\n") {
			norm = norm[:len(norm)-2]
		}
		if !strings.HasSuffix(norm, "\r\n") {
			norm += "\r\n"
		}
		return norm
	}

	// Relaxed (RFC 6376 §3.4.4):
	// 1. Ignore all whitespace at the end of lines
	// 2. Reduce all sequences of WSP within a line to a single SP
	// 3. Ignore all empty lines at the end of the message body
	// 4. If body is non-empty and does not end with CRLF, append CRLF; empty body -> ""
	if norm == "" {
		return ""
	}
	lines := strings.Split(norm, "\r\n")
	// Remove trailing empty lines
	end := len(lines)
	for end > 0 && lines[end-1] == "" {
		end--
	}
	if end == 0 {
		return ""
	}
	lines = lines[:end]

	var sb strings.Builder
	sb.Grow(len(norm) + 2)
	for _, line := range lines {
		// Trim trailing WSP first
		trimmed := strings.TrimRight(line, " \t")
		inWSP := false
		for i := 0; i < len(trimmed); i++ {
			c := trimmed[i]
			if c == ' ' || c == '\t' {
				if !inWSP {
					sb.WriteByte(' ')
					inWSP = true
				}
			} else {
				inWSP = false
				sb.WriteByte(c)
			}
		}
		sb.WriteString("\r\n")
	}
	return sb.String()
}

// StripBTagValue removes the value of the `b=` tag inside a raw DKIM-Signature header line,
// preserving `b=` and all surrounding tags/whitespace byte-for-byte (RFC 6376 §3.7).
func StripBTagValue(rawLine string) (string, error) {
	colon := strings.IndexByte(rawLine, ':')
	if colon < 0 {
		return "", errors.New("dkim: malformed DKIM-Signature line")
	}
	prefix := rawLine[:colon+1]
	val := rawLine[colon+1:]

	// Scan tag-list entries separated by ';' to find the exact tag named "b" (not "bh"!)
	pos := 0
	for pos < len(val) {
		segStart := pos
		semi := strings.IndexByte(val[pos:], ';')
		var segEnd int
		if semi >= 0 {
			segEnd = pos + semi
		} else {
			segEnd = len(val)
		}
		seg := val[segStart:segEnd]
		eq := strings.IndexByte(seg, '=')
		if eq > 0 {
			tagName := trimAllWSP(seg[:eq])
			if tagName == "b" {
				// Keep everything up to and including '=', drop everything after '=' up to ';' or end
				valEnd := segStart + eq + 1
				return prefix + val[:valEnd] + val[segEnd:], nil
			}
		}
		if semi < 0 {
			break
		}
		pos = segEnd + 1
	}
	return "", errors.New("dkim: b= tag not found in DKIM-Signature header")
}

// ExtractEmailAddress normalizes an RFC 5322 From header value into lowercase "local@domain".
// Example: `"Alice Smith" <Alice.Smith@Gmail.COM>` -> `alice.smith@gmail.com`.
func ExtractEmailAddress(fromVal string) string {
	s := strings.TrimSpace(strings.ReplaceAll(fromVal, "\r\n", " "))
	if lt := strings.LastIndexByte(s, '<'); lt >= 0 {
		if gt := strings.IndexByte(s[lt+1:], '>'); gt >= 0 {
			s = s[lt+1 : lt+1+gt]
		}
	}
	return strings.ToLower(strings.TrimSpace(s))
}
