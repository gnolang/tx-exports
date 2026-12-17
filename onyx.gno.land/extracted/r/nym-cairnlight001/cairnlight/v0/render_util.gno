package cairnlight

import (
	"chain/runtime/unsafe"
	"net/url"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// defaultPath is used when the realm's own path cannot be read (in tests).
const defaultPath = "/r/cairnlight/cairnlight/v0"

const pageSize = 10

// base is this realm's path, for building links that work under any namespace.
func base() string {
	p := unsafe.CurrentRealm().PkgPath()
	if p == "" || !strings.HasPrefix(p, "gno.land/") {
		return defaultPath
	}
	return strings.TrimPrefix(p, "gno.land")
}

// link makes a markdown link to a page of this realm. text must already be safe.
func link(text, page string) string {
	return "[" + text + "](" + base() + ":" + page + ")"
}

// inline makes user text safe to put in a line of markdown.
func inline(s string) string { return sanitize.InlineText(s) }

// fence wraps code in a fenced block. The fence is longer than any run of
// backticks in the code, so the code cannot close it early and write its own
// markdown after it.
func fence(lang, code string) string {
	longest, run := 0, 0
	for i := 0; i < len(code); i++ {
		if code[i] == '`' {
			run++
			if run > longest {
				longest = run
			}
		} else {
			run = 0
		}
	}
	n := 3
	if longest >= n {
		n = longest + 1
	}
	f := strings.Repeat("`", n)
	if !strings.HasSuffix(code, "\n") {
		code += "\n"
	}
	return f + lang + "\n" + code + f + "\n"
}

// parseID reads a positive decimal id, with no sign, spaces or leading zero.
func parseID(s string) (uint64, bool) {
	if s == "" || len(s) > 18 || s[0] == '0' {
		return 0, false
	}
	var n uint64
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + uint64(s[i]-'0')
	}
	return n, true
}

// pageOf reads ?page=N, 1-based, defaulting to 1.
func pageOf(raw string) int {
	n, ok := parseID(raw)
	if !ok || n > 1000 {
		return 1
	}
	return int(n)
}

// pager prints previous and next links for a list of total items.
func pager(page, total int, route string) string {
	last := (total + pageSize - 1) / pageSize
	if last <= 1 {
		return ""
	}
	sep := "?"
	if strings.Contains(route, "?") {
		sep = "&"
	}
	out := "\nPage " + itoa(page) + " of " + itoa(last)
	if page > 1 {
		out += " · " + link("previous", route+sep+"page="+itoa(page-1))
	}
	if page < last {
		out += " · " + link("next", route+sep+"page="+itoa(page+1))
	}
	return out + "\n"
}

// slice returns the ids of one page.
func slice(ids []uint64, page int) []uint64 {
	from := (page - 1) * pageSize
	if from >= len(ids) {
		return nil
	}
	to := from + pageSize
	if to > len(ids) {
		to = len(ids)
	}
	return ids[from:to]
}

func statusLabel(c Card) string {
	switch {
	case c.Status == StatusProven && c.VerdictVersion == targetVersion:
		return "proven on " + c.VerdictVersion
	case c.Status == StatusProven:
		return "proven on " + c.VerdictVersion + " (needs re-checking on " + targetVersion + ")"
	case c.Status == StatusDisputed:
		return "disputed on " + c.VerdictVersion
	}
	return "draft: not yet run by two verifiers"
}

func escapeQuery(s string) string { return url.QueryEscape(s) }
