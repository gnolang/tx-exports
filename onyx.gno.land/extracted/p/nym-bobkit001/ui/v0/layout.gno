package ui

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Page joins blocks into one page. It is plain concatenation with the
// spacing fixed up, so blocks can come from anywhere.
func Page(blocks ...string) string {
	var b strings.Builder
	for _, blk := range blocks {
		blk = strings.Trim(blk, "\n")
		if blk == "" {
			continue
		}
		b.WriteString(blk)
		b.WriteString("\n\n")
	}
	return b.String()
}

// Title is the page heading, with an optional subtitle under it. Both are
// text. The title is the page's only level-1 heading by convention.
func Title(title, subtitle string) string {
	var b strings.Builder
	if t := Text(title); t != "" {
		b.WriteString("# " + t + "\n\n")
	}
	if s := Text(subtitle); s != "" {
		b.WriteString(s + "\n\n")
	}
	return b.String()
}

// Heading is a heading of the given level (2 to 6). gnoweb lists level 2
// and deeper headings in the page's table of contents. The text is escaped.
func Heading(level int, s string) string {
	if level < 2 {
		level = 2
	}
	if level > 6 {
		level = 6
	}
	t := Text(s)
	if t == "" {
		return ""
	}
	return strings.Repeat("#", level) + " " + t + "\n\n"
}

// Section is a level-2 heading followed by its body. The title is text;
// the body is markdown.
func Section(title string, body ...string) string {
	var b strings.Builder
	b.WriteString(Heading(2, title))
	for _, blk := range body {
		b.WriteString(block(blk))
	}
	return b.String()
}

// Paragraph is a paragraph of plain text. Line breaks in s become spaces,
// and markdown in s is shown as typed.
func Paragraph(s string) string {
	return block(Text(s))
}

// Markdown is a paragraph of markdown you trust: text built from Bold,
// Link, Code and the like. It is kept within its block, so an open fence
// or container tag in it cannot spill into the rest of the page. For
// plain text use Paragraph; for markdown a user wrote use UserMarkdown.
func Markdown(md string) string {
	return inner(md)
}

// UserMarkdown renders markdown a user wrote (a post, a comment, a bio) so
// it keeps its paragraphs, emphasis, links and code, but cannot add
// headings, tables, gno-* tags or anything that would restyle the page
// around it.
func UserMarkdown(s string) string {
	return block(sanitize.Block(s))
}

// Divider is a horizontal rule.
func Divider() string {
	return "---\n\n"
}

// Quote is a block quote of plain text.
func Quote(s string) string {
	t := Text(s)
	if t == "" {
		return ""
	}
	return "> " + t + "\n\n"
}

// List is a bulleted list. Each item is markdown on one line.
func List(items ...string) string {
	var b strings.Builder
	for _, it := range items {
		it = oneLine(it)
		if it == "" {
			continue
		}
		b.WriteString("- " + escapeListStart(it) + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	b.WriteString("\n")
	return b.String()
}

// NumberedList is a numbered list. Each item is markdown on one line.
func NumberedList(items ...string) string {
	var b strings.Builder
	n := 0
	for _, it := range items {
		it = oneLine(it)
		if it == "" {
			continue
		}
		n++
		b.WriteString(strconv.Itoa(n) + ". " + escapeListStart(it) + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	b.WriteString("\n")
	return b.String()
}

// Columns lays content out side by side. Each argument is one column of
// markdown. gnoweb stacks the columns on narrow screens.
func Columns(cols ...string) string {
	kept := make([]string, 0, len(cols))
	for _, c := range cols {
		kept = append(kept, c)
	}
	if len(kept) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("<gno-columns>\n\n")
	for i, c := range kept {
		if i > 0 {
			b.WriteString("<gno-columns-sep>\n\n")
		}
		body := inner(c)
		if body == "" {
			// An empty column still takes its share of the row.
			body = "&nbsp;\n\n"
		}
		b.WriteString(body)
	}
	b.WriteString("</gno-columns>\n\n")
	return b.String()
}

// Grid lays cells out in rows of perRow columns. A short last row is not
// padded, so its cells grow to fill it. perRow is clamped to 1..6.
func Grid(perRow int, cells ...string) string {
	if perRow < 1 {
		perRow = 1
	}
	if perRow > 6 {
		perRow = 6
	}
	if len(cells) == 0 {
		return ""
	}
	if perRow == 1 {
		var b strings.Builder
		for _, c := range cells {
			b.WriteString(block(c))
		}
		return b.String()
	}
	var b strings.Builder
	for i := 0; i < len(cells); i += perRow {
		// No padding cells: gnoweb stacks columns on a phone, and an
		// empty one leaves a gap.
		end := i + perRow
		if end > len(cells) {
			end = len(cells)
		}
		b.WriteString(Columns(cells[i:end]...))
	}
	return b.String()
}

// Frame draws a bordered box around markdown. On its own in a column, a
// frame becomes a card that fills the column, so cards in a row match in
// height.
func Frame(body ...string) string {
	var content strings.Builder
	for _, blk := range body {
		content.WriteString(block(blk))
	}
	c := inner(content.String())
	if c == "" {
		return ""
	}
	return "<gno-frame>\n\n" + c + "</gno-frame>\n\n"
}

// Card is a framed box with a title, an optional icon and link, a body and
// a footer.
//
// gnoweb cannot make a whole box a link, so a card with Href links its
// icon and title, and ends with a button to the same place. Action is the
// button's label ("Open" when empty).
type Card struct {
	Icon   string // gno-icon name shown before the title
	Title  string // text
	Href   string // where the title and the card's button go
	Action string // text; the button's label, for a card with Href
	Body   string // markdown
	Footer string // markdown, after the body
}

// String renders the card.
func (c Card) String() string {
	return c.render(true)
}

// render draws the card, with or without its button.
func (c Card) render(button bool) string {
	var parts []string
	href := sanitize.URL(c.Href)
	label := strings.TrimSpace(Icon(c.Icon) + " " + Text(oneLine(c.Title)))
	switch {
	case label == "":
	case href != "":
		parts = append(parts, "**["+label+"]("+href+")**")
	default:
		parts = append(parts, "**"+label+"**")
	}
	if c.Body != "" {
		parts = append(parts, c.Body)
	}
	if c.Footer != "" {
		parts = append(parts, c.Footer)
	}
	if href != "" && button {
		action := c.Action
		if strings.TrimSpace(action) == "" {
			action = "Open"
		}
		parts = append(parts, Buttons(Button(action, href, Outline)))
	}
	return Frame(parts...)
}

// Cards lays cards out in a grid of perRow columns.
func Cards(perRow int, cards ...Card) string {
	cells := make([]string, len(cards))
	for i, c := range cards {
		cells[i] = c.String()
	}
	return Grid(perRow, cells...)
}

// Hero is a framed banner for the top of a page: a large title, a line of
// text and a row of actions (usually Buttons).
func Hero(title, text string, actions ...string) string {
	var parts []string
	if t := Text(title); t != "" {
		parts = append(parts, "# "+t)
	}
	if t := Text(text); t != "" {
		parts = append(parts, t)
	}
	if a := Buttons(actions...); a != "" {
		parts = append(parts, a)
	}
	return Frame(parts...)
}

// Footer is a closing line under a divider, for credits and links. It is
// markdown.
func Footer(md string) string {
	md = oneLine(md)
	if md == "" {
		return ""
	}
	return Divider() + md + "\n\n"
}

// escapeListStart keeps an item's own leading marker ("-", "1.", "#") from
// turning it into a nested list or heading.
func escapeListStart(s string) string {
	if s == "" {
		return s
	}
	switch s[0] {
	case '-', '+', '*', '#', '>':
		return `\` + s
	}
	i := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i++
	}
	if i > 0 && i < len(s) && (s[i] == '.' || s[i] == ')') {
		return s[:i] + `\` + s[i:]
	}
	return s
}

