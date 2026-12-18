package poll

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	pageSize    = 10
	copyCommand = "npx github:SannyDermawan/Sourdough- new poll my-poll"
)

// Render shows the polls, newest first.
//
//	""                    first page
//	"page/2"              another page
//	"poll/3"              one poll
//	"json/2"              a page as JSON, for web apps
//	"vote/3/g1..."        the option an address chose, as JSON
func Render(path string) string {
	pages := crumb.Pages(polls.Size(), pageSize)
	switch {
	case path == "json" || strings.HasPrefix(path, "json/"):
		return renderJSON(crumb.PageOf(path, "json/", pages), pages)
	case strings.HasPrefix(path, "vote/"):
		return renderVote(strings.TrimPrefix(path, "vote/"))
	case strings.HasPrefix(path, "poll/"):
		return renderOne(strings.TrimPrefix(path, "poll/"))
	}
	page := crumb.PageOf(path, "page/", pages)
	link := strings.TrimPrefix(self, "gno.land")

	var b strings.Builder
	b.WriteString("# Polls\n\n")
	b.WriteString("Polls: " + strconv.Itoa(polls.Size()) + ". One address, one vote. ")
	b.WriteString("[Create a poll](" + link + "$help&func=Create)\n\n")
	if polls.Size() == 0 {
		b.WriteString("No polls yet. Start the first one.\n\n")
	}
	height := runtime.ChainHeight()
	each(page, func(p *poll) {
		b.WriteString("## [" + sanitize.InlineText(p.question) + "](" + link + ":poll/" + strconv.Itoa(p.id) + ")\n\n")
		b.WriteString(status(p, height) + "\n\n")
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

func renderOne(raw string) string {
	id, err := strconv.Atoi(raw)
	if err != nil || polls.Get(key(id)) == nil {
		return "# Poll not found\n"
	}
	p := polls.Get(key(id)).(*poll)
	link := strings.TrimPrefix(self, "gno.land")
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(p.question) + "\n\n")
	b.WriteString(status(p, runtime.ChainHeight()) + "\n\n")
	for i, option := range p.options {
		b.WriteString("- " + sanitize.InlineText(option) + ": " + strconv.Itoa(p.counts[i]) + "\n")
	}
	b.WriteString("\nAsked by " + crumb.Short(p.author.String()) + " at block " + strconv.FormatInt(p.created, 10) + ". ")
	b.WriteString("[All polls](" + link + ")\n")
	return b.String()
}

func renderVote(raw string) string {
	slash := strings.IndexByte(raw, '/')
	if slash < 0 {
		return `{"option":-1}`
	}
	id, err := strconv.Atoi(raw[:slash])
	if err != nil || polls.Get(key(id)) == nil {
		return `{"option":-1}`
	}
	choice := polls.Get(key(id)).(*poll).voters.Get(raw[slash+1:])
	if choice == nil {
		return `{"option":-1}`
	}
	return `{"option":` + strconv.Itoa(choice.(int)) + `}`
}

func renderJSON(page, pages int) string {
	height := runtime.ChainHeight()
	var items []string
	each(page, func(p *poll) {
		options := make([]string, len(p.options))
		counts := make([]string, len(p.counts))
		for i := range p.options {
			options[i] = crumb.JSON(p.options[i])
			counts[i] = strconv.Itoa(p.counts[i])
		}
		items = append(items, `{"id":`+strconv.Itoa(p.id)+
			`,"author":`+crumb.JSON(p.author.String())+
			`,"question":`+crumb.JSON(p.question)+
			`,"options":[`+strings.Join(options, ",")+`]`+
			`,"counts":[`+strings.Join(counts, ",")+`]`+
			`,"created":`+strconv.FormatInt(p.created, 10)+
			`,"closes":`+strconv.FormatInt(p.closes, 10)+
			`,"closed":`+strconv.FormatBool(height >= p.closes)+`}`)
	})
	return `{"total":` + strconv.Itoa(polls.Size()) +
		`,"page":` + strconv.Itoa(page) +
		`,"pages":` + strconv.Itoa(pages) +
		`,"height":` + strconv.FormatInt(height, 10) +
		`,"polls":[` + strings.Join(items, ",") + `]}`
}

func status(p *poll, height int64) string {
	votes := 0
	for _, n := range p.counts {
		votes += n
	}
	text := strconv.Itoa(votes) + " votes. "
	if votes == 1 {
		text = "1 vote. "
	}
	if height >= p.closes {
		return text + "Closed at block " + strconv.FormatInt(p.closes, 10) + "."
	}
	return text + "Open until block " + strconv.FormatInt(p.closes, 10) + "."
}

// each visits one page of polls, newest first.
func each(page int, visit func(*poll)) {
	polls.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, value any) bool {
		visit(value.(*poll))
		return false
	})
}
