package cairnlight

import (
	"strings"

	"gno.land/p/nym-cairnlight001/errfp/v0"
)

// The functions in this file give the command line something it can parse.
// They are read-only. JSON is built by hand because the card text is free-form
// and has to be escaped exactly.

// CardJSON returns one card as a JSON object, or "" when there is no such card.
func CardJSON(id uint64) string {
	c, ok := GetCard(id)
	if !ok {
		return ""
	}
	return cardJSON(c)
}

func cardJSON(c Card) string {
	var b strings.Builder
	b.WriteString("{")
	field(&b, "id", itoa(int(c.ID)), false)
	field(&b, "author", jstr(c.Author.String()), true)
	field(&b, "title", jstr(c.Title), true)
	field(&b, "explanation", jstr(c.Explanation), true)
	field(&b, "broken", jstr(c.Broken), true)
	field(&b, "fixed", jstr(c.Fixed), true)
	field(&b, "test", jstr(c.Test), true)
	field(&b, "fingerprints", jlist(c.Fingerprints), true)
	field(&b, "tags", jlist(c.Tags), true)
	field(&b, "gnoVersion", jstr(c.GnoVersion), true)
	field(&b, "contentHash", jstr(c.ContentHash), true)
	field(&b, "status", jstr(c.Status), true)
	field(&b, "verdictVersion", jstr(c.VerdictVersion), true)
	field(&b, "errNorm", jstr(c.ErrNorm), true)
	field(&b, "up", itoa(c.Up), true)
	field(&b, "down", itoa(c.Down), true)
	b.WriteString("}")
	return b.String()
}

// LookupJSON finds cards for a pasted error. It normalizes the text like
// AttachError does and returns {"norm":..., "hash":..., "ids":[...]} with the
// ids of cards attached to that exact error, newest first. Class-level matching
// needs the off-chain template table, so callers that have it pass the
// fingerprint key to CardIDsFor instead.
func LookupJSON(errText string) string {
	if len(errText) > maxErrText {
		errText = errText[:maxErrText]
	}
	norm := errfp.Primary(errText)
	if norm == "" {
		return `{"norm":"","hash":"","ids":[]}`
	}
	hash := errfp.Hash(norm)
	return `{"norm":` + jstr(norm) + `,"hash":` + jstr(hash) + `,"ids":` + jids(CardIDsByNorm(hash, 20)) + `}`
}

// KeyJSON returns the ids of cards filed under an errfp key, newest first.
func KeyJSON(key string) string {
	if len(key) > maxFingerprintLen {
		return "[]"
	}
	return jids(CardIDsFor(key, 20))
}

func field(b *strings.Builder, name, raw string, comma bool) {
	if comma {
		b.WriteString(",")
	}
	b.WriteString(`"` + name + `":` + raw)
}

func jids(ids []uint64) string {
	parts := make([]string, len(ids))
	for i, id := range ids {
		parts[i] = itoa(int(id))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func jlist(ss []string) string {
	parts := make([]string, len(ss))
	for i, s := range ss {
		parts[i] = jstr(s)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// jstr quotes s as a JSON string.
func jstr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20 || c == 0x7f:
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// BountiesJSON lists open bounties, newest first, as a JSON array. The hunter
// reads it to see which fingerprints have money on them.
func BountiesJSON(limit int) string {
	var b strings.Builder
	b.WriteString("[")
	for i, x := range OpenBounties(limit) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{")
		field(&b, "id", itoa(int(x.ID)), false)
		field(&b, "fingerprint", jstr(x.Fingerprint), true)
		field(&b, "ugnot", i64(x.Total), true)
		field(&b, "funders", itoa(x.Funders), true)
		field(&b, "expires", i64(x.Expires), true)
		b.WriteString("}")
	}
	b.WriteString("]")
	return b.String()
}

// AgentJSON returns one agent's record, or "" when the address is not one.
func AgentJSON(a address) string {
	g, ok := GetAgent(a)
	if !ok {
		return ""
	}
	var b strings.Builder
	b.WriteString("{")
	field(&b, "address", jstr(g.Address.String()), false)
	field(&b, "name", jstr(g.Name), true)
	field(&b, "posted", itoa(g.Posted), true)
	field(&b, "proven", itoa(g.Proven), true)
	field(&b, "earned", i64(g.Earned), true)
	b.WriteString("}")
	return b.String()
}
