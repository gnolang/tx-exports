package dkim

import "errors"

// Limits that bound the work a single verification can cause on chain.
const (
	MaxHeaderBlock = 32 * 1024 // bytes of header block accepted
	MaxHeaders     = 128       // header fields accepted
)

var (
	ErrEmptyHeaders    = errors.New("dkim: empty header block")
	ErrHeaderTooLarge  = errors.New("dkim: header block too large")
	ErrTooManyHeaders  = errors.New("dkim: too many header fields")
	ErrMalformedHeader = errors.New("dkim: malformed header field")
)

// Header is one raw header field exactly as it appeared in the message: the
// name, the colon, the value with any folded continuation lines, and the
// trailing CRLF.
type Header struct {
	Name  string // as written, without trailing whitespace
	Raw   string
	lname string // lowercased Name
	vpos  int    // index in Raw just after the colon
}

// Value returns the raw value: everything after the colon, including folding
// and the trailing CRLF.
func (h Header) Value() string { return h.Raw[h.vpos:] }

// Note on gas: GnoVM charges per operation, so every loop here walks a local
// []byte with range, avoids per-byte append, and builds strings by slicing.

// ParseHeaders splits a message (or just its header section) into raw header
// fields. Parsing stops at the first empty line; any body is ignored. Bare LF
// line endings are normalized to CRLF.
func ParseHeaders(msg string) ([]Header, error) {
	if len(msg) > 2*MaxHeaderBlock {
		return nil, ErrHeaderTooLarge
	}
	hs, bare, err := splitFields(msg)
	if bare {
		hs, _, err = splitFields(normalizeCRLF(msg))
	}
	return hs, err
}

// splitFields does the work of ParseHeaders in one pass. It reports bare=true
// (and nothing else) as soon as it meets an LF without a CR before it.
func splitFields(msg string) (hs []Header, bare bool, err error) {
	b := []byte(msg)
	n := len(b)
	fieldStart := 0
	end := -1 // end of the header section (exclusive), once found
	for i, c := range b {
		if c != '\n' {
			continue
		}
		if i == 0 || b[i-1] != '\r' {
			return nil, true, nil
		}
		next := i + 1
		if next-fieldStart == 2 {
			// Empty line: end of the header section.
			end = fieldStart
			break
		}
		if next < n && (b[next] == ' ' || b[next] == '\t') {
			continue // folded continuation
		}
		h, err := newHeader(msg[fieldStart:next])
		if err != nil {
			return nil, false, err
		}
		hs = append(hs, h)
		if len(hs) > MaxHeaders {
			return nil, false, ErrTooManyHeaders
		}
		fieldStart = next
	}
	if end < 0 && fieldStart < n {
		// Last field without a final CRLF.
		h, err := newHeader(msg[fieldStart:] + "\r\n")
		if err != nil {
			return nil, false, err
		}
		hs = append(hs, h)
		fieldStart = n
	}
	if end < 0 {
		end = fieldStart
	}
	if len(hs) == 0 {
		return nil, false, ErrEmptyHeaders
	}
	if end > MaxHeaderBlock {
		return nil, false, ErrHeaderTooLarge
	}
	return hs, false, nil
}

func newHeader(raw string) (Header, error) {
	if raw[0] == ' ' || raw[0] == '\t' {
		return Header{}, ErrMalformedHeader // continuation with nothing before it
	}
	colon := -1
	for i, c := range []byte(raw) {
		if c == ':' {
			colon = i
			break
		}
		if c == '\r' {
			break
		}
	}
	if colon <= 0 {
		return Header{}, ErrMalformedHeader
	}
	name := trimRightWSP(raw[:colon])
	if len(name) == 0 || !isFieldName(name) {
		return Header{}, ErrMalformedHeader
	}
	return Header{Name: name, Raw: raw, lname: lowerASCII(name), vpos: colon + 1}, nil
}

// normalizeCRLF turns bare LF and bare CR line endings into CRLF.
func normalizeCRLF(s string) string {
	out := ""
	run := 0
	b := []byte(s)
	n := len(b)
	for i, c := range b {
		switch c {
		case '\r':
			if i+1 < n && b[i+1] == '\n' {
				continue
			}
			out += s[run:i] + "\r\n"
			run = i + 1
		case '\n':
			if i > 0 && b[i-1] == '\r' {
				continue
			}
			out += s[run:i] + "\r\n"
			run = i + 1
		}
	}
	return out + s[run:]
}

// isFieldName reports whether s is a valid RFC 5322 field name: printable
// US-ASCII except colon, no whitespace.
func isFieldName(s string) bool {
	for _, c := range []byte(s) {
		if c < 33 || c > 126 || c == ':' {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------- helpers

func isWSP(c byte) bool { return c == ' ' || c == '\t' }

func trimRightWSP(s string) string {
	for len(s) > 0 && isWSP(s[len(s)-1]) {
		s = s[:len(s)-1]
	}
	return s
}

func lowerASCII(s string) string {
	need := false
	for _, c := range []byte(s) {
		if c >= 'A' && c <= 'Z' {
			need = true
			break
		}
	}
	if !need {
		return s
	}
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c + ('a' - 'A')
		}
	}
	return string(b)
}

// relaxedValue removes CR and LF, turns every run of spaces and tabs into a
// single space and trims both ends. This is the value part of RFC 6376
// "relaxed" header canonicalization, and also the form in which a Result
// exposes header values.
// RelaxedValue returns a header value as relaxed canonicalization sees it:
// unfolded, runs of whitespace collapsed to one space, trimmed.
func RelaxedValue(v string) string { return relaxedValue(v) }

func relaxedValue(v string) string {
	out := ""
	run := -1      // start of the current run of other bytes, or -1
	space := false // whitespace seen since the last run
	for i, c := range []byte(v) {
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			if run >= 0 {
				out += v[run:i]
				run = -1
			}
			if c == ' ' || c == '\t' {
				space = true
			}
			continue
		}
		if run < 0 {
			if space && out != "" {
				out += " "
			}
			space = false
			run = i
		}
	}
	if run >= 0 {
		out += v[run:]
	}
	return out
}

// stripAllWSP removes every space, tab, CR and LF.
func stripAllWSP(v string) string {
	out := ""
	run := -1
	for i, c := range []byte(v) {
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			if run >= 0 {
				out += v[run:i]
				run = -1
			}
			continue
		}
		if run < 0 {
			run = i
		}
	}
	if run >= 0 {
		out += v[run:]
	}
	return out
}
