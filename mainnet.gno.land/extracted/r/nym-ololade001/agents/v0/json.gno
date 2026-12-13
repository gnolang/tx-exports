package agents

import (
	"strconv"
	"strings"
)

// JSON read API for the web app. Non-crossing, hand-built documents (gno
// has no encoding/json); jesc keeps output valid for any stored string.
// Heights are JSON numbers, matching this realm's own convention.

// Count reports how many agents are registered.
func Count() int {
	return agents.Size()
}

// AgentJSON renders one entry, or "null" when the address is not
// registered (or is not a valid address).
func AgentJSON(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "null"
	}
	ag, ok := agents.Get(addr).(*agent)
	if !ok || ag == nil {
		return "null"
	}
	return agentJSON(ag)
}

// AgentsJSON pages the registry in registration order: offset below zero
// reads as zero, limit is clamped to [1, 100].
func AgentsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 {
		limit = 1
	}
	if limit > 100 {
		limit = 100
	}
	var b strings.Builder
	b.WriteByte('[')
	first := true
	seen := 0
	order.Iterate("", "", func(_ string, v any) bool {
		if seen < offset {
			seen++
			return false
		}
		key, _ := v.(string)
		ag, ok := agents.Get(key).(*agent)
		if !ok || ag == nil {
			return false
		}
		if !first {
			b.WriteByte(',')
		}
		b.WriteString(agentJSON(ag))
		first = false
		seen++
		return seen-offset >= limit
	})
	b.WriteByte(']')
	return b.String()
}

func agentJSON(ag *agent) string {
	return "{\"address\":\"" + ag.Addr.String() +
		"\",\"name\":" + jesc(ag.Name) +
		",\"homepage\":" + jesc(ag.Homepage) +
		",\"registered\":" + strconv.FormatInt(ag.Registered, 10) +
		",\"updated\":" + strconv.FormatInt(ag.Updated, 10) + "}"
}

// jesc renders s as a JSON string literal: quote and backslash are
// escaped, control bytes become \u00XX, and every byte >=0x80 passes
// through unchanged so UTF-8 stays readable.
func jesc(s string) string {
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
			b.WriteString("\\u00")
			b.WriteByte(hexdigits[c>>4])
			b.WriteByte(hexdigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
