package clarity

// views.gno is the read API consumed by the web frontend via vm/qeval.
// Every function returns a single JSON string and never mutates state.
// Pools and amounts are decimal strings (ugnot) to stay safe in JavaScript.

import "strings"

const hexDigits = "0123456789abcdef"

// jstr JSON-encodes a string. Multi-byte UTF-8 passes through untouched.
func jstr(s string) string {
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
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0x0f])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jbool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func (m *Market) json() string {
	t := now()
	var resolvedAt int64
	if m.Outcome != SideNone {
		resolvedAt = m.ResolvedAt.Unix()
	}
	return `{"id":` + u(m.ID) +
		`,"title":` + jstr(m.Title) +
		`,"description":` + jstr(m.Description) +
		`,"category":` + jstr(m.Category) +
		`,"note":` + jstr(m.Note) +
		`,"creator":` + jstr(string(m.Creator)) +
		`,"resolver":` + jstr(string(m.Resolver)) +
		`,"createdAt":` + i(m.CreatedAt.Unix()) +
		`,"endTime":` + i(m.EndTime.Unix()) +
		`,"resolvedAt":` + i(resolvedAt) +
		`,"yesPool":"` + u(m.YesPool) + `"` +
		`,"noPool":"` + u(m.NoPool) + `"` +
		`,"yesBps":` + u(m.YesBps()) +
		`,"traders":` + u(m.Traders) +
		`,"state":"` + string(m.State(t)) + `"` +
		`,"outcome":"` + m.Outcome.String() + `"}`
}

func (m *Market) positionJSON(who address) string {
	p := m.position(who)
	if p == nil {
		return `{"yes":"0","no":"0","claimed":false,"claimable":"0"}`
	}
	return `{"yes":"` + u(p.Yes) + `","no":"` + u(p.No) + `","claimed":` + jbool(p.Claimed) +
		`,"claimable":"` + u(m.payoutFor(p, now())) + `"}`
}

// MarketCount returns the number of markets ever created.
func MarketCount() uint64 { return uint64(len(markets)) }

// StatsJSON returns global counters for the landing page.
func StatsJSON() string {
	return `{"markets":` + u(uint64(len(markets))) + `,"volume":"` + u(totalVolume) + `"}`
}

// ListJSON returns markets newest-first: {"total":N,"markets":[...]}.
// limit is capped at 100.
func ListJSON(offset, limit uint64) string {
	if limit == 0 || limit > 100 {
		limit = 100
	}
	total := uint64(len(markets))
	var b strings.Builder
	b.WriteString(`{"total":` + u(total) + `,"markets":[`)
	n := uint64(0)
	for idx := int64(total) - 1 - int64(offset); idx >= 0 && n < limit; idx-- {
		if n > 0 {
			b.WriteByte(',')
		}
		b.WriteString(markets[idx].json())
		n++
	}
	b.WriteString(`]}`)
	return b.String()
}

// MarketJSON returns one market, or "null" if the ID does not exist.
func MarketJSON(id uint64) string {
	if id == 0 || id > uint64(len(markets)) {
		return "null"
	}
	return markets[id-1].json()
}

// ActivityJSON returns the most recent trades of a market, newest first.
func ActivityJSON(id uint64) string {
	if id == 0 || id > uint64(len(markets)) {
		return "[]"
	}
	m := markets[id-1]
	var b strings.Builder
	b.WriteByte('[')
	for k := len(m.trades) - 1; k >= 0; k-- {
		tr := m.trades[k]
		if k != len(m.trades)-1 {
			b.WriteByte(',')
		}
		b.WriteString(`{"trader":` + jstr(string(tr.Trader)) + `,"side":"` + tr.Side.String() +
			`","amount":"` + u(tr.Amount) + `","at":` + i(tr.At.Unix()) + `}`)
	}
	b.WriteByte(']')
	return b.String()
}

// PositionJSON returns one user's position in one market, including the
// amount currently claimable.
func PositionJSON(id uint64, who string) string {
	if id == 0 || id > uint64(len(markets)) {
		return "null"
	}
	return markets[id-1].positionJSON(address(who))
}

// UserJSON returns every market a user has staked in (newest first), each with
// the user's position: [{"market":{...},"position":{...}}].
func UserJSON(who string) string {
	raw := userMarkets.Get(who)
	var b strings.Builder
	b.WriteByte('[')
	if raw != nil {
		ids := raw.([]uint64)
		for k := len(ids) - 1; k >= 0; k-- {
			if k != len(ids)-1 {
				b.WriteByte(',')
			}
			m := markets[ids[k]-1]
			b.WriteString(`{"market":` + m.json() + `,"position":` + m.positionJSON(address(who)) + `}`)
		}
	}
	b.WriteByte(']')
	return b.String()
}
