package tc

import (
	"strconv"
	"strings"

	"gno.land/r/nym-thoughtcrime001/tc/storage"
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

func threadRowJSON(t *storage.Thread) string {
	return `{"id":` + jint(t.ID) + `,"title":` + jstr(t.Title) +
		`,"author":` + jstr(t.Author.String()) + `,"name":` + jstr(DisplayName(t.Author)) +
		`,"created":` + strconv.FormatInt(t.Created, 10) + `,"tags":` + jtags(t.Tags) +
		`,"score":` + jint(t.Score) + `,"tips":` + strconv.FormatInt(t.Tips, 10) + `,"replies":` + jint(t.ReplyCount()) + `}`
}

func rowsJSON(list []*storage.Thread) string {
	parts := make([]string, len(list))
	for i, t := range list {
		parts[i] = threadRowJSON(t)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// ThreadsJSON lists threads, PageSize per page; tag filters (optional).
// sortBy is "new" (default) or "top".
func ThreadsJSON(tag, sortBy string, page int) string {
	list, p, pages, total := listThreads(tag, normSort(sortBy), page)
	return `{"page":` + jint(p) + `,"pages":` + jint(pages) + `,"total":` + jint(total) + `,"threads":` + rowsJSON(list) + `}`
}

// TagsJSON returns the most used tags: [{"tag":..,"count":..},...].
func TagsJSON() string {
	tags, counts := storage.TopTags(TopTagsShown)
	parts := make([]string, len(tags))
	for i := range tags {
		parts[i] = `{"tag":` + jstr(tags[i]) + `,"count":` + jint(counts[i]) + `}`
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// SearchJSON is a naive case-insensitive text search over the newest threads.
func SearchJSON(q string) string {
	list := search(q)
	return `{"page":1,"pages":1,"total":` + jint(len(list)) + `,"threads":` + rowsJSON(list) + `}`
}

// ThreadJSON returns one thread with its body and a page of replies.
// sortBy "top" orders replies by score, otherwise oldest first.
func ThreadJSON(id int, sortBy string, page int) string {
	t := storage.GetThread(id)
	if t == nil {
		return `{"error":"not found"}`
	}
	list, p, pages := listReplies(t, normSort(sortBy), page)
	rs := make([]string, 0, len(list))
	for _, r := range list {
		s := `{"id":` + jint(r.ID) + `,"author":` + jstr(r.Author.String()) + `,"name":` + jstr(DisplayName(r.Author)) +
			`,"created":` + strconv.FormatInt(r.Created, 10) + `,"score":` + jint(r.Score) + `,"tips":` + strconv.FormatInt(r.Tips, 10) +
			`,"body":` + jstr(r.Body) + `,"quote":` + jint(r.QuoteOf)
		if q := t.Reply(r.QuoteOf); q != nil {
			s += `,"quoteText":` + jstr(DisplayName(q.Author)+": "+snippet(q.Body))
		}
		rs = append(rs, s+"}")
	}
	row := threadRowJSON(t)
	return row[:len(row)-1] + `,"body":` + jstr(t.Body) + `,"page":` + jint(p) + `,"pages":` + jint(pages) + `,"replyList":[` + strings.Join(rs, ",") + `]}`
}

// UserJSON returns a profile and a page of the user's threads (newest first).
func UserJSON(addr string, page int) string {
	if len(addr) < 12 {
		return `{"error":"bad address"}`
	}
	_, bio := storage.GetProfile(addr)
	list, p, pages := listUser(addr, page)
	return `{"addr":` + jstr(addr) + `,"name":` + jstr(DisplayName(address(addr))) + `,"bio":` + jstr(bio) +
		`,"page":` + jint(p) + `,"pages":` + jint(pages) + `,"threads":` + rowsJSON(list) + `}`
}
