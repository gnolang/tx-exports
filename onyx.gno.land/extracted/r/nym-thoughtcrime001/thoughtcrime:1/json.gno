package thoughtcrime

import (
	"sort"
	"strconv"
	"strings"
)

// JSON read API for independent clients (static frontends). All functions are
// read-only and return pure-ASCII JSON: control characters and every non-ASCII
// rune are written as \uXXXX, so the text survives any string quoting layer.

const hexDigits = "0123456789abcdef"

func u4(r rune) string {
	return `\u` + string(hexDigits[(r>>12)&15]) + string(hexDigits[(r>>8)&15]) + string(hexDigits[(r>>4)&15]) + string(hexDigits[r&15])
}

func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r == '\n':
			b.WriteString(`\n`)
		case r == '\r':
			b.WriteString(`\r`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r >= 0x7f && r < 0x10000:
			b.WriteString(u4(r))
		case r >= 0x10000:
			r -= 0x10000
			b.WriteString(u4(0xD800 + (r >> 10)))
			b.WriteString(u4(0xDC00 + (r & 0x3FF)))
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jtags(tags []string) string {
	parts := make([]string, len(tags))
	for i, t := range tags {
		parts[i] = jstr(t)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func jint(n int) string { return strconv.Itoa(n) }

func threadRowJSON(t *Thread) string {
	return `{"id":` + jint(t.ID) + `,"category":` + jstr(t.Category) + `,"title":` + jstr(t.Title) +
		`,"author":` + jstr(t.Author.String()) + `,"name":` + jstr(DisplayName(t.Author)) +
		`,"created":` + strconv.FormatInt(t.Created, 10) + `,"tags":` + jtags(t.Tags) +
		`,"score":` + jint(t.Score) + `,"tips":` + strconv.FormatInt(t.Tips, 10) + `,"replies":` + jint(len(t.Replies)) + `}`
}

func pageNum(page, total int) (p, pages, lo, hi int) {
	pages = (total + PageSize - 1) / PageSize
	if pages == 0 {
		pages = 1
	}
	p = page
	if p < 1 {
		p = 1
	}
	if p > pages {
		p = pages
	}
	lo = (p - 1) * PageSize
	hi = lo + PageSize
	if hi > total {
		hi = total
	}
	return
}

func listJSON(list []*Thread, sortBy string, page int) string {
	list = sorted(list, sortBy)
	p, pages, lo, hi := pageNum(page, len(list))
	parts := make([]string, 0, hi-lo)
	for _, t := range list[lo:hi] {
		parts = append(parts, threadRowJSON(t))
	}
	return `{"page":` + jint(p) + `,"pages":` + jint(pages) + `,"total":` + jint(len(list)) + `,"threads":[` + strings.Join(parts, ",") + `]}`
}

// ThreadsJSON lists threads, PageSize per page. Filter by category or tag
// (both optional; tag wins). sortBy is "new" (default) or "top".
func ThreadsJSON(category, tag, sortBy string, page int) string {
	var list []*Thread
	switch {
	case tag != "":
		if v := tagIndex.Get(tag); v != nil {
			for _, id := range v.([]int) {
				list = append(list, threads[id-1])
			}
		}
	case category != "":
		for _, t := range threads {
			if t.Category == category {
				list = append(list, t)
			}
		}
	default:
		list = threads
	}
	return listJSON(list, sortBy, page)
}

// SearchJSON is a naive case-insensitive text search (newest first, max 50).
func SearchJSON(q string) string {
	q = strings.ToLower(strings.TrimSpace(q))
	var parts []string
	if q != "" {
		for i := len(threads) - 1; i >= 0 && len(parts) < 50; i-- {
			t := threads[i]
			if strings.Contains(strings.ToLower(t.Title), q) || strings.Contains(strings.ToLower(t.Body), q) {
				parts = append(parts, threadRowJSON(t))
			}
		}
	}
	return `{"page":1,"pages":1,"total":` + jint(len(parts)) + `,"threads":[` + strings.Join(parts, ",") + `]}`
}

func firstLineRaw(b string) string {
	if i := strings.Index(b, "\n"); i >= 0 {
		b = b[:i]
	}
	n := 0
	for i := range b {
		if n == 140 {
			return b[:i] + "…"
		}
		n++
	}
	return b
}

// ThreadJSON returns one thread with its body and a page of replies.
// sortBy "top" orders replies by score, otherwise oldest first.
func ThreadJSON(id int, sortBy string, page int) string {
	if id < 1 || id > len(threads) {
		return `{"error":"not found"}`
	}
	t := threads[id-1]
	list := make([]*Comment, len(t.Replies))
	copy(list, t.Replies)
	if sortBy == "top" {
		sort.Sort(&byFn{n: len(list), swap: func(i, j int) { list[i], list[j] = list[j], list[i] }, less: func(i, j int) bool {
			return list[i].Score > list[j].Score || (list[i].Score == list[j].Score && list[i].ID < list[j].ID)
		}})
	}
	p, pages, lo, hi := pageNum(page, len(list))
	rs := make([]string, 0, hi-lo)
	for _, r := range list[lo:hi] {
		s := `{"id":` + jint(r.ID) + `,"author":` + jstr(r.Author.String()) + `,"name":` + jstr(DisplayName(r.Author)) +
			`,"created":` + strconv.FormatInt(r.Created, 10) + `,"score":` + jint(r.Score) + `,"tips":` + strconv.FormatInt(r.Tips, 10) +
			`,"body":` + jstr(r.Body) + `,"quote":` + jint(r.QuoteOf)
		if r.QuoteOf != 0 {
			q := t.Replies[r.QuoteOf-1]
			s += `,"quoteText":` + jstr(DisplayName(q.Author)+": "+firstLineRaw(q.Body))
		}
		rs = append(rs, s+"}")
	}
	row := threadRowJSON(t)
	return row[:len(row)-1] + `,"body":` + jstr(t.Body) + `,"page":` + jint(p) + `,"pages":` + jint(pages) + `,"replyList":[` + strings.Join(rs, ",") + `]}`
}

// UserJSON returns a profile and the user's threads (newest first).
func UserJSON(addr string) string {
	if len(addr) < 12 {
		return `{"error":"bad address"}`
	}
	bio := ""
	if v := profiles.Get(addr); v != nil {
		bio = v.(*Profile).Bio
	}
	var parts []string
	for i := len(threads) - 1; i >= 0; i-- {
		if threads[i].Author.String() == addr {
			parts = append(parts, threadRowJSON(threads[i]))
		}
	}
	return `{"addr":` + jstr(addr) + `,"name":` + jstr(DisplayName(address(addr))) + `,"bio":` + jstr(bio) + `,"threads":[` + strings.Join(parts, ",") + `]}`
}
// redeploy test
