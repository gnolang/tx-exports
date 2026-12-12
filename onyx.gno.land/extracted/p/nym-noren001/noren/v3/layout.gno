package noren

import (
	"strings"
)

// Layout is how a page arranges its header and links. Together with a curtain
// (Theme) it makes a template; changing either is one field.
type Layout struct {
	Key  string
	Name string
	Note string // one line for editors
}

var layouts = []Layout{
	{Key: "stack", Name: "Stack", Note: "One button per line, under a centred header."},
	{Key: "cards", Name: "Cards", Note: "Each link a card, two to a row."},
	{Key: "grid", Name: "Grid", Note: "Three buttons to a row, for many short links."},
	{Key: "split", Name: "Split", Note: "You on the left, your links on the right."},
	{Key: "minimal", Name: "Minimal", Note: "No curtain: a small header and a plain list."},
}

// DefaultLayout is used when a page has not chosen one.
const DefaultLayout = "stack"

// Layouts returns the five layouts in display order.
func Layouts() []Layout {
	out := make([]Layout, len(layouts))
	copy(out, layouts)
	return out
}

// CheckLayout accepts "" (the default) or a known layout key.
func CheckLayout(key string) error {
	if key == "" {
		return nil
	}
	for _, l := range layouts {
		if l.Key == key {
			return nil
		}
	}
	return ErrUnknownLayout
}

func layoutOrDefault(key string) string {
	if key == "" || CheckLayout(key) != nil {
		return DefaultLayout
	}
	return key
}

func button(l Link) string {
	return `<gno-button href="` + Attr(linkDest(l.URL)) + `" label="` + Attr(l.Label) + `" variant="outline" />`
}

// validLinks drops any link that no longer validates, so a Profile built by
// any caller is drawn safely.
func validLinks(links []Link) []Link {
	out := make([]Link, 0, len(links))
	for _, l := range links {
		if checkLink(l) == nil {
			out = append(out, l)
		}
	}
	return out
}

func groupHeading(g LinkGroup) string {
	if g.Name == "" {
		return ""
	}
	return "### " + Text(g.Name) + "\n\n"
}

// renderStack draws one button per line.
func renderStack(groups []LinkGroup) string {
	var b strings.Builder
	for _, g := range groups {
		b.WriteString(groupHeading(g))
		for _, l := range g.Links {
			b.WriteString(button(l) + "\n\n")
		}
	}
	return b.String()
}

// renderRows draws links in rows of perRow columns; card wraps each link in a
// frame, which gnoweb draws as a card when it is alone in its column.
func renderRows(groups []LinkGroup, perRow int, card bool) string {
	var b strings.Builder
	cell := func(l Link) string {
		if card {
			return "<gno-frame>\n\n**" + Text(l.Label) + "**\n\n" + button(Link{Label: "Open", URL: l.URL}) + "\n\n</gno-frame>\n"
		}
		return button(l) + "\n"
	}
	for _, g := range groups {
		b.WriteString(groupHeading(g))
		for i := 0; i < len(g.Links); i += perRow {
			row := g.Links[i:]
			if len(row) > perRow {
				row = row[:perRow]
			}
			if len(row) == 1 && card {
				// A lone card spans the row instead of sitting in half of it.
				b.WriteString(cell(row[0]) + "\n")
				continue
			}
			b.WriteString("<gno-columns>\n\n")
			for j, l := range row {
				if j > 0 {
					b.WriteString("\n<gno-columns-sep />\n\n")
				}
				b.WriteString(cell(l))
			}
			b.WriteString("\n</gno-columns>\n\n")
		}
	}
	return b.String()
}

// renderList draws a plain markdown list.
func renderList(groups []LinkGroup) string {
	var b strings.Builder
	for _, g := range groups {
		b.WriteString(groupHeading(g))
		for _, l := range g.Links {
			b.WriteString("- [" + Text(l.Label) + "](" + linkDest(l.URL) + ")\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// RenderLinks draws the visible links in the given layout, under their group
// headings.
func RenderLinks(links []Link, layout string) string {
	groups := GroupLinks(validLinks(links))
	if len(groups) == 0 {
		return ""
	}
	switch layoutOrDefault(layout) {
	case "cards":
		return renderRows(groups, 2, true)
	case "grid":
		return renderRows(groups, 3, false)
	case "minimal":
		return renderList(groups)
	}
	return renderStack(groups) // stack, and split's right column
}
