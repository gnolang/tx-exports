package markets

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

func jsonQuote(value string) string {
	// Keep the inner JSON ASCII so the typed qeval result wraps it with
	// JSON-compatible quoting, including when names contain invisible runes.
	const digits = "0123456789abcdef"
	var out strings.Builder
	writeUnicode := func(code rune) {
		out.WriteString("\\u")
		out.WriteByte(digits[(code>>12)&15])
		out.WriteByte(digits[(code>>8)&15])
		out.WriteByte(digits[(code>>4)&15])
		out.WriteByte(digits[code&15])
	}
	out.WriteByte('"')
	for _, ch := range value {
		switch {
		case ch == '"' || ch == '\\':
			out.WriteByte('\\')
			out.WriteByte(byte(ch))
		case ch > 0xffff:
			code := ch - 0x10000
			writeUnicode(0xd800 + (code >> 10))
			writeUnicode(0xdc00 + (code & 0x3ff))
		case ch < 32 || ch >= 127:
			writeUnicode(ch)
		default:
			out.WriteByte(byte(ch))
		}
	}
	out.WriteByte('"')
	return out.String()
}

func MarketJSON(id uint64) string {
	m := find(id)
	if m == nil {
		return "null"
	}
	var out strings.Builder
	out.WriteString(ufmt.Sprintf(`{"id":%d,"kind":%d,"question":%s,"rules":%s,"rulesHash":%s,"closeAt":%d,"priceBps":%d,"phase":%s,"res":%d,"volume":%d,"caseId":%d,"demo":%t,"lp":{"funding":%d,"fees":%d,"released":{"yes":%d,"no":%d},"poolValue":%d},"history":[`,
		m.id, m.kind, jsonQuote(m.question), jsonQuote(m.rules), jsonQuote(m.rulesHash), m.closes,
		Probability(m.id), jsonQuote(phase(m, time.Now().Unix())), m.result, m.volume, m.caseID, m.demo,
		m.funding, m.earnedFees, m.releasedYes, m.releasedNo, m.poolValue()))
	for i, point := range m.orderedHistory() {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString(ufmt.Sprintf(`{"at":%d,"bps":%d}`, point.at, point.bps))
	}
	out.WriteString("]}")
	return out.String()
}

func MarketsJSON(offset, limit int) string {
	if offset < 0 || limit <= 0 || limit > 20 || uint64(offset) >= marketCount {
		return "[]"
	}
	var out strings.Builder
	out.WriteByte('[')
	id := marketCount - uint64(offset)
	for i := 0; i < limit && id > 0; i++ {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString(MarketJSON(id))
		id--
	}
	out.WriteByte(']')
	return out.String()
}

func StatsJSON() string {
	return `{"markets":` + strconv.FormatUint(marketCount, 10) + `,"settled":` + strconv.FormatUint(settledCount, 10) + "}"
}
