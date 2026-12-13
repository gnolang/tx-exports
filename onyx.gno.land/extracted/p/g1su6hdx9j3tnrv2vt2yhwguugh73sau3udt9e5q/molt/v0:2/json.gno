package molt

import (
	"strconv"
	"strings"
)

// JSON describes the Source for clients that read it with vm/qeval. Heights
// that do not apply yet are 0.
func (s *Source) JSON() string {
	var b strings.Builder
	b.WriteString(`{"state":` + quote(s.state.String()))
	b.WriteString(`,"home":` + quote(s.home))
	b.WriteString(`,"successor":` + quote(s.successor))
	b.WriteString(`,"note":` + quote(s.note))
	b.WriteString(`,"notice":` + i64(s.notice))
	b.WriteString(`,"deadline":` + i64(s.deadline))
	b.WriteString(`,"announcedAt":` + i64(s.announcedAt))
	b.WriteString(`,"checkedInAt":` + i64(s.checkedInAt))
	exportFrom, thawFrom := int64(0), int64(0)
	if s.state == Announced || s.state == Frozen {
		exportFrom = s.ExportFrom()
	}
	if s.state == Frozen {
		thawFrom = s.ThawFrom()
	}
	b.WriteString(`,"exportFrom":` + i64(exportFrom))
	b.WriteString(`,"frozenAt":` + i64(s.frozenAt))
	b.WriteString(`,"thawFrom":` + i64(thawFrom))
	b.WriteString(`,"movedAt":` + i64(s.movedAt))
	b.WriteString(`,"cursor":` + strconv.Itoa(s.cursor))
	b.WriteString(`,"total":` + strconv.Itoa(s.total))
	b.WriteString(`,"digest":` + quote(s.Digest()))
	b.WriteString(`,"coins":` + i64(s.coins))
	b.WriteString(`,"burned":[`)
	for i, p := range s.burned {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(quote(p))
	}
	b.WriteString("]}")
	return b.String()
}

// JSON describes the Sink for clients that read it with vm/qeval.
func (k *Sink) JSON() string {
	return `{"state":` + quote(k.state.String()) +
		`,"home":` + quote(k.home) +
		`,"predecessor":` + quote(k.predecessor) +
		`,"count":` + strconv.Itoa(k.count) +
		`,"digest":` + quote(k.Digest()) +
		`,"coins":` + i64(k.coins) +
		`,"openedAt":` + i64(k.openedAt) + `}`
}

// quote writes s as a JSON string. strconv.Quote is close but writes Go
// escapes such as \x01, which JSON does not allow.
func quote(s string) string {
	const hexdigits = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte(hexdigits[c>>4])
			b.WriteByte(hexdigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
