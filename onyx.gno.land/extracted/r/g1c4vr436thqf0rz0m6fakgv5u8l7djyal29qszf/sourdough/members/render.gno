package members

import (
	"strconv"
	"strings"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
)

const (
	pageSize    = 20
	copyCommand = "npx github:SannyDermawan/Sourdough- new members my-members"
)

// Render lists the members, earliest first.
//
//	""            first page
//	"page/2"      another page
//	"json/2"      a page as JSON, for web apps
//	"who/g1..."   one member as JSON, or null
func Render(path string) string {
	pages := crumb.Pages(order.Size(), pageSize)
	if path == "json" || strings.HasPrefix(path, "json/") {
		return renderJSON(crumb.PageOf(path, "json/", pages), pages)
	}
	if strings.HasPrefix(path, "who/") {
		value := byAddress.Get(strings.TrimPrefix(path, "who/"))
		if value == nil {
			return "null"
		}
		return memberJSON(value.(*member))
	}
	page := crumb.PageOf(path, "page/", pages)
	link := strings.TrimPrefix(self, "gno.land")

	var b strings.Builder
	b.WriteString("# Members\n\n")
	b.WriteString("Members: " + strconv.Itoa(order.Size()) + ". ")
	b.WriteString("[Join](" + link + "$help&func=Join)\n\n")
	if order.Size() == 0 {
		b.WriteString("Nobody has joined yet.\n\n")
	}
	each(page, func(m *member) {
		// Names are validated to [a-z0-9_-], so they are safe Markdown text.
		b.WriteString("- **" + m.name + "** " + crumb.Short(m.address.String()) + ", joined at block " + strconv.FormatInt(m.joined, 10) + "\n")
	})
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[Previous](" + link + ":page/" + strconv.Itoa(page-1) + ") ")
	}
	if page < pages {
		b.WriteString("[Next](" + link + ":page/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n\n---\n\nCopy this app with Sourdough: `" + copyCommand + "`\n")
	return b.String()
}

func renderJSON(page, pages int) string {
	var items []string
	each(page, func(m *member) {
		items = append(items, memberJSON(m))
	})
	return `{"total":` + strconv.Itoa(order.Size()) +
		`,"page":` + strconv.Itoa(page) +
		`,"pages":` + strconv.Itoa(pages) +
		`,"members":[` + strings.Join(items, ",") + `]}`
}

func memberJSON(m *member) string {
	return `{"address":` + crumb.JSON(m.address.String()) +
		`,"name":` + crumb.JSON(m.name) +
		`,"joined":` + strconv.FormatInt(m.joined, 10) + `}`
}

// each visits one page of members in join order.
func each(page int, visit func(*member)) {
	order.IterateByOffset((page-1)*pageSize, pageSize, func(_ string, value any) bool {
		visit(value.(*member))
		return false
	})
}
