package cairnlight

import "strings"

// fail builds the message for a rejected call.
func fail(msg string) string { return "cairnlight: " + msg }

// checkText rejects text that is the wrong size or carries control characters.
// Multi-line fields may hold newlines, tabs and carriage returns; nothing else
// below 0x20, and not DEL.
func checkText(name, s string, min, max int, multiline bool) {
	if len(s) < min {
		if min == 1 {
			panic(fail(name + " is required"))
		}
		panic(fail(name + " is too short"))
	}
	if len(s) > max {
		panic(fail(name + " is too long (limit " + itoa(max) + " bytes)"))
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if multiline && (c == '\n' || c == '\t' || c == '\r') {
			continue
		}
		if c < 0x20 || c == 0x7f {
			panic(fail(name + " contains a control character"))
		}
	}
}

// validFingerprint accepts the keys errfp produces: they start with "gno:" and
// are printable ASCII (a subject can hold spaces and symbols).
func checkFingerprint(fp string) {
	if len(fp) == 0 || len(fp) > maxFingerprintLen {
		panic(fail("a fingerprint must be 1 to " + itoa(maxFingerprintLen) + " bytes"))
	}
	if !strings.HasPrefix(fp, "gno:") {
		panic(fail("a fingerprint must start with gno:"))
	}
	for i := 0; i < len(fp); i++ {
		if fp[i] < 0x20 || fp[i] > 0x7e {
			panic(fail("a fingerprint must be printable ASCII"))
		}
	}
}

func checkTag(tag string) {
	if len(tag) == 0 || len(tag) > maxTagLen {
		panic(fail("a tag must be 1 to " + itoa(maxTagLen) + " bytes"))
	}
	if tag[0] == '-' {
		panic(fail("a tag cannot start with '-'"))
	}
	for i := 0; i < len(tag); i++ {
		c := tag[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			panic(fail("a tag may only hold lower-case letters, digits and '-'"))
		}
	}
}

// checkVersion accepts things like v1.8.0 and v1.8.0-rc.1.
func checkVersion(v string) {
	if len(v) < 2 || len(v) > maxVersionLen || v[0] != 'v' {
		panic(fail("gnoVersion must look like v1.8.0 (at most " + itoa(maxVersionLen) + " bytes)"))
	}
	for i := 1; i < len(v); i++ {
		c := v[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-') {
			panic(fail("gnoVersion may only hold lower-case letters, digits, '.' and '-'"))
		}
	}
}

// parseList splits a comma-separated argument, trims spaces, drops empty
// elements (so a trailing comma is fine), removes duplicates and checks each
// element. A transaction argument is a string, so lists arrive this way.
func parseList(name, csv string, max int, check func(string)) []string {
	var out []string
	if csv == "" {
		return out
	}
	if len(csv) > max*(maxFingerprintLen+1) {
		panic(fail(name + " is too long"))
	}
	for _, part := range strings.Split(csv, ",") {
		p := strings.TrimSpace(part)
		if p == "" {
			continue
		}
		check(p)
		dup := false
		for _, have := range out {
			if have == p {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		if len(out) == max {
			panic(fail("too many " + name + " (limit " + itoa(max) + ")"))
		}
		out = append(out, p)
	}
	return out
}

func clampLimit(n int) int {
	if n < 1 {
		return 1
	}
	if n > maxListLimit {
		return maxListLimit
	}
	return n
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b [20]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	return string(b[i:])
}
