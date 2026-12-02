package axon

import "strings"

// ValidSlug reports whether s is a safe identifier: 1..maxLen chars from
// [a-z0-9] plus '-', '_' and (optionally) '.', '/', starting with a
// letter or digit. Names and topics are validated at write time, which
// is what makes rendering them back without escaping safe.
func ValidSlug(s string, maxLen int, allowSlash bool) bool {
	if len(s) == 0 || len(s) > maxLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
		case c == '-' || c == '_' || c == '.':
		case c == '/' && allowSlash:
		default:
			return false
		}
	}
	c := s[0]
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
}

// ValidJobName validates a keeper job name.
func ValidJobName(s string) bool { return ValidSlug(s, MaxNameLen, false) }

// ValidTopicName validates a bus topic name (slashes allowed for
// namespacing, e.g. "vault.tick" or "oracle/prices").
func ValidTopicName(s string) bool { return ValidSlug(s, MaxTopicLen, true) }

// PushDLQ appends to the dead-letter ring buffer, dropping the oldest
// entries beyond DLQCapacity.
func PushDLQ(buf []DLQEntry, e DLQEntry) []DLQEntry {
	buf = append(buf, e)
	if len(buf) > DLQCapacity {
		buf = buf[len(buf)-DLQCapacity:]
	}
	return buf
}

// PushExec appends to the execution-history ring buffer, dropping the
// oldest entries beyond HistoryCapacity.
func PushExec(buf []ExecRecord, r ExecRecord) []ExecRecord {
	buf = append(buf, r)
	if len(buf) > HistoryCapacity {
		buf = buf[len(buf)-HistoryCapacity:]
	}
	return buf
}

// EscapeJSON escapes a string for inclusion in a JSON string literal.
// Payloads are arbitrary realm-supplied text, so JSON getters must not
// emit them raw.
func EscapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if s[i] < 0x20 {
				b.WriteString(" ")
			} else {
				b.WriteByte(s[i])
			}
		}
	}
	return b.String()
}
