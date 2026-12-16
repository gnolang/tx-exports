package hub

import (
	"strings"
)

// The ema wall's wishes are packed into strings, like recent supporters
// (DECISIONS.md ADR-15, ADR-18): one string per chunk of 20 wishes in st.ema,
// and one for the page's pinned wishes. One wish per line, oldest first:
//
//	id|fan|height|hidden|text
//
// A new wish then adds only its own line to storage. A slice of structs would
// store an object per wish (measured on hub v1: 666 bytes for a one-character
// wish). The text comes last and may contain "|"; it never contains a line
// break, since every wish passes noren.CheckLine.

func encodeEma(entries []emaEntry) string {
	lines := make([]string, len(entries))
	for i, e := range entries {
		h := "0"
		if e.hidden {
			h = "1"
		}
		lines[i] = i64(int64(e.id)) + "|" + e.fan.String() + "|" + i64(e.at) + "|" + h + "|" + e.text
	}
	return strings.Join(lines, "\n")
}

func decodeEma(s string) []emaEntry {
	out := []emaEntry{}
	if s == "" {
		return out
	}
	for _, line := range strings.Split(s, "\n") {
		f := strings.SplitN(line, "|", 5)
		if len(f) != 5 {
			panic("noren hub: corrupt wish")
		}
		out = append(out, emaEntry{id: int(atoi64(f[0])), fan: address(f[1]), at: atoi64(f[2]), hidden: f[3] == "1", text: f[4]})
	}
	return out
}

// getChunk returns a chunk's wishes, and whether the chunk exists.
func getChunk(p *page, chunk int) ([]emaEntry, bool) {
	v := st.ema.Get(emaKey(p, chunk))
	if v == nil {
		return nil, false
	}
	return decodeEma(v.(string)), true
}

func setChunk(p *page, chunk int, entries []emaEntry) {
	st.ema.Set(emaKey(p, chunk), encodeEma(entries))
}

func pinnedOf(p *page) []emaEntry {
	return decodeEma(p.pinnedLog)
}

func setPinned(p *page, entries []emaEntry) {
	p.pinnedLog = encodeEma(entries)
}
