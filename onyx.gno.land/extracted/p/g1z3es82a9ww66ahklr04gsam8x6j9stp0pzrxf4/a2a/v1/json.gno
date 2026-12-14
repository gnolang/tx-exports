package a2a

import (
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const hexDigits = "0123456789abcdef"

// quote returns s as a JSON string literal; invalid UTF-8 becomes U+FFFD.
// Runs of bytes that need no escaping are copied with one WriteString: a
// per-byte write costs ~20K gas per byte.
func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	start := 0
	for i := 0; i < len(s); {
		c := s[i]
		if c >= 0x20 && c < utf8.RuneSelf && c != '"' && c != '\\' {
			i++
			continue
		}
		b.WriteString(s[start:i])
		if c >= utf8.RuneSelf {
			r, size := utf8.DecodeRuneInString(s[i:])
			if r == utf8.RuneError && size == 1 {
				b.WriteString("\ufffd")
			} else {
				b.WriteString(s[i : i+size])
			}
			i += size
			start = i
			continue
		}
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			b.WriteString(`\u00`)
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0xf])
		}
		i++
		start = i
	}
	b.WriteString(s[start:])
	b.WriteByte('"')
	return b.String()
}

// StatusJSON is {"id":..,"status":{"state":..}}, the result of a
// state-changing call; GetTaskStatus has the full task. Building the full JSON
// in a tx costs ~15M gas plus ~8K per byte of free text.
func StatusJSON(id string, s State) string {
	return `{"id":` + quote(id) + `,"status":{"state":"` + string(s) + `"}}`
}

func rfc3339(unix int64) string {
	return time.Unix(unix, 0).UTC().Format(time.RFC3339)
}

func quoteList(items []string) string {
	parts := make([]string, len(items))
	for i, it := range items {
		parts[i] = quote(it)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// JSON renders the task in A2A v1 shape; Behalf fields live in metadata.gno.
func (t *Task) JSON() string { return t.json("") }

// PaymentJSON is JSON with the payment's payee and amount (ugnot) appended to
// metadata.gno.
func (t *Task) PaymentJSON(payee string, amount int64) string {
	return t.json(`,"payee":` + quote(payee) + `,"amount":` + strconv.FormatInt(amount, 10))
}

func (t *Task) json(extraGno string) string {
	last := Event{At: 0}
	if n := len(t.History); n > 0 {
		last = t.History[n-1]
	}
	var b strings.Builder
	b.WriteString(`{"id":` + quote(t.ID))
	b.WriteString(`,"contextId":` + quote(t.ContextID))
	b.WriteString(`,"status":{"state":` + quote(string(t.State)))
	b.WriteString(`,"timestamp":` + quote(rfc3339(last.At)))
	if t.Message != "" {
		b.WriteString(`,"message":` + quote(t.Message))
	}
	b.WriteString(`},"artifacts":[`)
	if t.ArtifactURI != "" || t.ArtifactHash != "" {
		b.WriteString(`{"artifactId":` + quote(t.ID+"-artifact"))
		b.WriteString(`,"parts":[{"kind":"text","text":` + quote(t.ArtifactURI) + `}]`)
		b.WriteString(`,"metadata":{"hash":` + quote(t.ArtifactHash) + `}}`)
	}
	b.WriteString(`],"history":[`)
	for i, e := range t.History {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"state":` + quote(string(e.State)))
		b.WriteString(`,"timestamp":` + quote(rfc3339(e.At)))
		b.WriteString(`,"note":` + quote(e.Note) + `}`)
	}
	b.WriteString(`],"metadata":{"gno":{"client":` + quote(t.Client))
	b.WriteString(`,"provider":` + quote(t.Provider))
	b.WriteString(`,"skill":` + quote(t.Skill))
	b.WriteString(`,"inputHash":` + quote(t.InputHash))
	b.WriteString(`,"inputURI":` + quote(t.InputURI))
	b.WriteString(`,"paymentId":` + quote(t.PaymentID))
	b.WriteString(`,"deadline":` + strconv.FormatInt(t.Deadline, 10) + extraGno + `}}}`)
	return b.String()
}
