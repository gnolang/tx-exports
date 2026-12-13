package molt

import (
	"strconv"
	"strings"
)

// JSON describes the Source for clients that read it with vm/qeval. Heights
// that do not apply yet are 0.
func (s *Source) JSON() string {
	var b strings.Builder
	b.WriteString(`{"state":` + strconv.Quote(s.state.String()))
	b.WriteString(`,"home":` + strconv.Quote(s.home))
	b.WriteString(`,"successor":` + strconv.Quote(s.successor))
	b.WriteString(`,"note":` + strconv.Quote(s.note))
	b.WriteString(`,"notice":` + i64(s.notice))
	b.WriteString(`,"deadline":` + i64(s.deadline))
	b.WriteString(`,"announcedAt":` + i64(s.announcedAt))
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
	b.WriteString(`,"digest":` + strconv.Quote(s.Digest()))
	b.WriteString(`,"coins":` + i64(s.coins))
	b.WriteString(`,"burned":[`)
	for i, p := range s.burned {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(p))
	}
	b.WriteString("]}")
	return b.String()
}

// JSON describes the Sink for clients that read it with vm/qeval.
func (k *Sink) JSON() string {
	return `{"state":` + strconv.Quote(k.state.String()) +
		`,"home":` + strconv.Quote(k.home) +
		`,"predecessor":` + strconv.Quote(k.predecessor) +
		`,"count":` + strconv.Itoa(k.count) +
		`,"digest":` + strconv.Quote(k.Digest()) +
		`,"coins":` + i64(k.coins) +
		`,"openedAt":` + i64(k.openedAt) + `}`
}
