package escrow

import "strings"

// Test helpers: the body canonicalization a submitter performs before calling
// Release (web/lib/escrowBody.ts is the browser's copy).

// canonBody is the body canonicalization of RFC 6376 §3.4.3 (simple) and
// §3.4.4 (relaxed). Line endings are normalized to CRLF first, as a mail
// client saving the message may have written bare LFs.
func canonBody(body, canon string) string {
	lines := strings.Split(strings.ReplaceAll(body, "\r\n", "\n"), "\n")
	if canon == "relaxed" {
		for i, l := range lines {
			lines[i] = strings.TrimRight(collapseWSP(l), " ")
		}
	}
	// Trailing empty lines are ignored (the split leaves one "" after a final CRLF).
	n := len(lines)
	for n > 0 && lines[n-1] == "" {
		n--
	}
	if n == 0 {
		if canon == "relaxed" {
			return ""
		}
		return "\r\n"
	}
	return strings.Join(lines[:n], "\r\n") + "\r\n"
}

// collapseWSP turns each run of spaces and tabs into one space.
func collapseWSP(s string) string {
	if !strings.ContainsAny(s, "\t") && !strings.Contains(s, "  ") {
		return s
	}
	var b strings.Builder
	space := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == ' ' || c == '\t' {
			if !space {
				b.WriteByte(' ')
			}
			space = true
			continue
		}
		space = false
		b.WriteByte(c)
	}
	return b.String()
}
