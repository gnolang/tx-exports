package hearthboard

import (
	"strconv"
	"strings"
)

// parseTags turns "Docs, rust ,docs" into ["docs", "rust"]. It panics on
// invalid input so a typo never silently drops a tag.
func parseTags(raw string) []string {
	var out []string
	for _, t := range strings.Split(raw, ",") {
		t = strings.ToLower(strings.TrimSpace(t))
		if t == "" {
			continue
		}
		if len(t) > 16 {
			panic("hearthboard: tag longer than 16 characters: " + t)
		}
		for i := 0; i < len(t); i++ {
			c := t[i]
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
				panic("hearthboard: tags may only use a-z, 0-9 and -: " + t)
			}
		}
		dup := false
		for _, e := range out {
			if e == t {
				dup = true
			}
		}
		if dup {
			continue
		}
		out = append(out, t)
		if len(out) > MaxTags {
			panic("hearthboard: at most " + strconv.Itoa(MaxTags) + " tags")
		}
	}
	return out
}

func hasTag(b *Bounty, tag string) bool {
	for _, t := range b.Tags {
		if t == tag {
			return true
		}
	}
	return false
}

// gnot formats ugnot as GNOT, for example 1500000 -> "1.5 GNOT".
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		f = strings.TrimRight(f, "0")
		s += "." + f
	}
	return s + " GNOT"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:7] + "..." + s[len(s)-5:]
}

// escape makes user text safe to embed in Markdown tables and paragraphs:
// no links, no raw HTML, no table breaks, no line breaks.
func escape(s string) string {
	r := strings.NewReplacer(
		"|", "/",
		"\r", " ",
		"\n", " ",
		"<", "&lt;",
		">", "&gt;",
		"[", "(",
		"]", ")",
		"`", "'",
	)
	return r.Replace(s)
}

// query splits "path?a=b&c=d" into the path and a small key/value lookup.
func splitQuery(full string) (string, map[string]string) {
	path, q, found := strings.Cut(full, "?")
	vals := map[string]string{}
	if !found {
		return path, vals
	}
	for _, kv := range strings.Split(q, "&") {
		k, v, _ := strings.Cut(kv, "=")
		if k != "" {
			vals[k] = v
		}
	}
	return path, vals
}
