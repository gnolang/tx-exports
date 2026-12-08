package court

import (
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

func CaseJSON(id uint64) string {
	if id == 0 || id > caseCount {
		return "null"
	}
	c := getCase(id)
	now := time.Now().Unix()
	result := c.ballot.Tally(now)
	ruling := 0
	if c.finalized {
		ruling = result.Ruling
	}
	var out strings.Builder
	out.WriteString(ufmt.Sprintf(`{"id":%d,"title":%s,"rulesHash":%s,"opener":%s,"phase":%s,"commitEnd":%d,"revealEnd":%d,"quorum":%d,"ruling":%d,"decisive":%t,"votes":[`,
		id, jsonQuote(c.title), jsonQuote(c.rulesHash), jsonQuote(c.opener), jsonQuote(phase(c, now)), c.commitEnd, c.revealEnd,
		c.quorum, ruling, c.finalized && result.Decisive))
	for i, vote := range result.Votes {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString(ufmt.Sprintf(`{"juror":%s,"vote":%d,"reason":%s}`, jsonQuote(string(vote.Juror)), vote.Vote, jsonQuote(vote.Reason)))
	}
	out.WriteString("]}")
	return out.String()
}

func CasesJSON(offset, limit int) string {
	if offset < 0 || limit <= 0 || limit > 20 || uint64(offset) >= caseCount {
		return "[]"
	}
	var out strings.Builder
	out.WriteByte('[')
	id := caseCount - uint64(offset)
	for i := 0; i < limit && id > 0; i++ {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString(CaseJSON(id))
		id--
	}
	out.WriteByte(']')
	return out.String()
}

func JurorJSON(a address) string {
	record := lookupJuror(a)
	if record == nil {
		return "null"
	}
	return ufmt.Sprintf(`{"address":%s,"stake":%d,"pending":%d,"registered":%d,"leaving":%d}`,
		jsonQuote(string(a)), record.stake, record.pending, record.registered, record.leaving)
}
