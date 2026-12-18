package guestbook

import (
	"strconv"
	"strings"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	pageSize    = 10
	copyCommand = "npx github:SannyDermawan/Sourdough- new guestbook my-guestbook"
)

// Render shows the book, newest message first.
//
//	""        first page
//	"page/2"  another page
//	"json/2"  the same page as JSON, for web apps
func Render(path string) string {
	pages := crumb.Pages(entries.Size(), pageSize)
	if path == "json" || strings.HasPrefix(path, "json/") {
		return renderJSON(crumb.PageOf(path, "json/", pages), pages)
	}
	page := crumb.PageOf(path, "page/", pages)
	link := strings.TrimPrefix(self, "gno.land")

	var b strings.Builder
	b.WriteString("# Guestbook\n\n")
	b.WriteString("Messages: " + strconv.Itoa(entries.Size()) + ". ")
	b.WriteString("[Sign the guestbook](" + link + "$help&func=Sign)\n\n")
	if entries.Size() == 0 {
		b.WriteString("No messages yet. Be the first to sign.\n\n")
	}
	each(page, func(e *entry) {
		b.WriteString(sanitize.InlineText(e.message) + "\n\n")
		b.WriteString("*" + crumb.Short(e.author.String()) + ", block " + strconv.FormatInt(e.height, 10) + "*\n\n")
	})
	if page > 1 {
		b.WriteString("[Newer](" + link + ":page/" + strconv.Itoa(page-1) + ") ")
	}
	if page < pages {
		b.WriteString("[Older](" + link + ":page/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n\n---\n\nCopy this app with Sourdough: `" + copyCommand + "`\n")
	return b.String()
}

func renderJSON(page, pages int) string {
	var items []string
	each(page, func(e *entry) {
		items = append(items, `{"id":`+strconv.Itoa(e.id)+
			`,"author":`+crumb.JSON(e.author.String())+
			`,"message":`+crumb.JSON(e.message)+
			`,"height":`+strconv.FormatInt(e.height, 10)+`}`)
	})
	return `{"total":` + strconv.Itoa(entries.Size()) +
		`,"page":` + strconv.Itoa(page) +
		`,"pages":` + strconv.Itoa(pages) +
		`,"entries":[` + strings.Join(items, ",") + `]}`
}

// each visits one page of messages, newest first.
func each(page int, visit func(*entry)) {
	entries.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, value any) bool {
		visit(value.(*entry))
		return false
	})
}
