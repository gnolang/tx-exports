// Package renderkit is a small set of building blocks for gnoweb pages:
// cards, columns, buttons, alerts, progress bars and step lists.
//
// Every helper returns plain gnoweb markdown, so a realm's Render can
// compose them freely. Helpers never trust their text arguments: use Text
// for anything a user supplied.
package renderkit

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Text makes untrusted text safe to embed in markdown: it drops control
// characters and line breaks, and escapes every character that markdown or
// gnoweb tags give a meaning to.
func Text(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			b.WriteRune(' ')
		case r < 0x20 || r == 0x7f:
			// drop
		case r == '<':
			b.WriteString("&lt;")
		case r == '>':
			b.WriteString("&gt;")
		case r == '&':
			b.WriteString("&amp;")
		case strings.ContainsRune("\\`*_{}[]()#+-.!|~\"'$", r):
			b.WriteRune('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// H returns a markdown heading of the given level (1-6) with an optional icon.
func H(level int, icon, title string) string {
	if level < 1 {
		level = 1
	}
	if level > 6 {
		level = 6
	}
	prefix := strings.Repeat("#", level) + " "
	if icon != "" {
		prefix += Icon(icon) + " "
	}
	return prefix + title + "\n\n"
}

// Icon returns an inline gnoweb icon. name must be a gnoweb icon name.
func Icon(name string) string {
	return `<gno-icon name="` + attr(name) + `" />`
}

// Button returns a gnoweb button linking to href.
// variant is "", "outline", "tip", "info", "note", "success", "warning" or "caution".
func Button(href, label, variant string) string {
	s := `<gno-button href="` + attr(href) + `" label="` + attr(label) + `"`
	if variant != "" {
		s += ` variant="` + attr(variant) + `"`
	}
	return s + " />"
}

// Card wraps markdown in a bordered gnoweb frame. Inside Columns it renders
// as a card.
func Card(body string) string {
	return "<gno-frame>\n" + strings.TrimRight(body, "\n") + "\n</gno-frame>\n"
}

// Columns lays out blocks side by side (gnoweb wraps them on small screens).
func Columns(blocks ...string) string {
	if len(blocks) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("<gno-columns>\n")
	for i, blk := range blocks {
		if i > 0 {
			b.WriteString("<gno-columns-sep>\n")
		}
		b.WriteString(strings.TrimRight(blk, "\n"))
		b.WriteString("\n")
	}
	b.WriteString("</gno-columns>\n\n")
	return b.String()
}

// Alert returns a gnoweb alert block. kind is NOTE, TIP, INFO, SUCCESS,
// WARNING or CAUTION.
func Alert(kind, title, body string) string {
	var b strings.Builder
	b.WriteString("> [!" + strings.ToUpper(kind) + "]")
	if title != "" {
		b.WriteString(" " + title)
	}
	b.WriteString("\n")
	for _, line := range strings.Split(strings.TrimRight(body, "\n"), "\n") {
		b.WriteString("> " + line + "\n")
	}
	return b.String() + "\n"
}

// Details returns a collapsible section.
func Details(summary, body string) string {
	return `<gno-details summary="` + attr(summary) + "\">\n" + strings.TrimRight(body, "\n") + "\n</gno-details>\n\n"
}

// Progress returns a text progress bar such as "▰▰▰▱ 3/4".
func Progress(done, total int) string {
	if total <= 0 {
		return ""
	}
	if done < 0 {
		done = 0
	}
	if done > total {
		done = total
	}
	return strings.Repeat("▰", done) + strings.Repeat("▱", total-done) + ufmt.Sprintf(" %d/%d", done, total)
}

// Step is one entry of a Steps list.
type Step struct {
	Title string
	Href  string // optional link
	Done  bool
}

// Steps renders a checklist of steps, linking those that have an Href.
func Steps(steps []Step) string {
	var b strings.Builder
	for i, s := range steps {
		mark := Icon("minus-circle")
		if s.Done {
			mark = Icon("check-circle")
		}
		title := s.Title
		if s.Href != "" {
			title = "[" + title + "](" + s.Href + ")"
		}
		b.WriteString(ufmt.Sprintf("%d. %s %s\n", i+1, mark, title))
	}
	return b.String() + "\n"
}

// Code returns a fenced code block. Fences inside src are defused.
func Code(lang, src string) string {
	src = strings.ReplaceAll(src, "```", "`\u200b``")
	return "```" + lang + "\n" + strings.TrimRight(src, "\n") + "\n```\n\n"
}

// Table renders a markdown table. Cells are used as given: escape untrusted
// cells with Text first.
func Table(header []string, rows [][]string) string {
	if len(header) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("| " + strings.Join(header, " | ") + " |\n|")
	for range header {
		b.WriteString(" --- |")
	}
	b.WriteString("\n")
	for _, r := range rows {
		cells := make([]string, len(header))
		for i := range header {
			if i < len(r) {
				cells[i] = strings.ReplaceAll(r[i], "|", "\\|")
			}
		}
		b.WriteString("| " + strings.Join(cells, " | ") + " |\n")
	}
	return b.String() + "\n"
}

// attr makes s safe inside a double-quoted tag attribute.
func attr(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r < 0x20 || r == 0x7f:
		case r == '"':
			b.WriteString("&quot;")
		case r == '<':
			b.WriteString("&lt;")
		case r == '>':
			b.WriteString("&gt;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
