package ui

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Trend is the direction of a stat's change.
type Trend int

const (
	Flat Trend = 0
	Up   Trend = 1
	Down Trend = -1
)

// Stat is a headline number in a card: a label, the value, and an optional
// change ("+12%") with its direction and a note ("this week").
type Stat struct {
	Label string // text
	Value string // text, shown large
	Icon  string // optional gno-icon name before the label
	Delta string // text, e.g. "+12%"
	Trend Trend  // picks the arrow shown before Delta
	Note  string // text after Delta, e.g. "vs last week"
	Href  string // optional link on the label
}

// String renders the stat as a card.
func (s Stat) String() string {
	return Frame(s.body())
}

// body is the stat without its frame.
func (s Stat) body() string {
	var top []string
	label := ""
	if s.Href != "" {
		label = Link(s.Label, s.Href)
	} else {
		label = Text(s.Label)
	}
	if s.Icon != "" {
		label = strings.TrimSpace(Icon(s.Icon) + " " + label)
	}
	if label != "" {
		top = append(top, label)
	}
	var change []string
	if s.Delta != "" {
		arrow := ""
		switch s.Trend {
		case Up:
			arrow = IconLabel("arrow-up-right", "up") + " "
		case Down:
			arrow = IconLabel("arrow-down-right", "down") + " "
		default:
			arrow = IconLabel("arrow-right", "unchanged") + " "
		}
		change = append(change, arrow+Bold(s.Delta))
	}
	if n := Text(s.Note); n != "" {
		change = append(change, n)
	}
	if len(change) > 0 {
		top = append(top, strings.Join(change, " "))
	}
	// A level-1 heading is the largest text gnoweb has, and gnoweb leaves
	// level-1 headings out of the table of contents, so stat values do not
	// clutter it.
	v := Text(s.Value)
	if v == "" {
		v = "—"
	}
	// Two lines, the value over its label and change, so stacked stats
	// stay short on a phone.
	out := "# " + v
	if len(top) > 0 {
		out += "\n\n" + strings.Join(top, " · ")
	}
	return out
}

// Stats lays stat cards out three to a row, or four as two by two.
func Stats(stats ...Stat) string {
	if len(stats) == 0 {
		return ""
	}
	per := 3
	if len(stats) == 4 {
		per = 2
	}
	cells := make([]string, len(stats))
	for i, s := range stats {
		cells[i] = s.String()
	}
	return Grid(per, cells...)
}

// Align is a table column's alignment.
type Align int

const (
	Left Align = iota
	Center
	Right
)

// Column describes one table column.
type Column struct {
	Title string // text
	Align Align
	// SortKey makes the header a sort link when the table has a SortLink:
	// clicking it sorts by this key, and clicking again flips the order.
	SortKey string
}

// Table is a data table. Cells are markdown: build them from components,
// or pass user text through Text first. Whatever a cell holds, it stays in
// its cell: line breaks become spaces and pipes are escaped.
type Table struct {
	Columns []Column
	Rows    [][]string
	// Empty is shown, in place of the table, when there are no rows.
	Empty string // text
	// Sorting. SortBy is the active key, Desc its order; SortLink returns
	// the URL that sorts by key in the given order.
	SortBy   string
	Desc     bool
	SortLink func(key string, desc bool) string
}

// String renders the table.
func (t Table) String() string {
	if len(t.Columns) == 0 {
		return ""
	}
	if len(t.Rows) == 0 {
		msg := t.Empty
		if msg == "" {
			msg = "Nothing here yet."
		}
		return Italic(msg) + "\n\n"
	}
	var b strings.Builder
	b.WriteString("|")
	for _, c := range t.Columns {
		b.WriteString(" " + t.header(c) + " |")
	}
	b.WriteString("\n|")
	for _, c := range t.Columns {
		switch c.Align {
		case Center:
			b.WriteString(" :---: |")
		case Right:
			b.WriteString(" ---: |")
		default:
			b.WriteString(" --- |")
		}
	}
	b.WriteString("\n")
	for _, row := range t.Rows {
		b.WriteString("|")
		for i := range t.Columns {
			cell := ""
			if i < len(row) {
				cell = cellText(row[i])
			}
			if cell == "" {
				cell = " "
			}
			b.WriteString(" " + cell + " |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")
	return b.String()
}

func (t Table) header(c Column) string {
	title := quiet(sanitize.TableCell(c.Title))
	if c.SortKey == "" || t.SortLink == nil {
		return title
	}
	desc := false
	mark := ""
	if t.SortBy == c.SortKey {
		desc = !t.Desc
		if t.Desc {
			mark = " ↓"
		} else {
			mark = " ↑"
		}
	}
	u := sanitize.URL(t.SortLink(c.SortKey, desc))
	if u == "" {
		return title + mark
	}
	return "[" + title + mark + "](" + u + ")"
}

// cellText keeps markdown in one table cell: one line, unescaped pipes
// escaped. Pipes inside code spans need the same escape in GFM tables.
func cellText(s string) string {
	s = oneLine(s)
	if !strings.Contains(s, "|") {
		return s
	}
	var b strings.Builder
	bs := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '|' && bs%2 == 0 {
			b.WriteByte('\\')
		}
		if c == '\\' {
			bs++
		} else {
			bs = 0
		}
		b.WriteByte(c)
	}
	return b.String()
}

// KeyValue lists labeled values, one per line: "**Label** value". Pass
// label, value pairs: labels are text, values markdown.
func KeyValue(pairs ...string) string {
	var b strings.Builder
	for i := 0; i+1 < len(pairs); i += 2 {
		label := Bold(pairs[i])
		val := oneLine(pairs[i+1])
		if label == "" && val == "" {
			continue
		}
		b.WriteString("- " + label)
		if val != "" {
			b.WriteString(" " + val)
		}
		b.WriteString("\n")
	}
	if b.Len() == 0 {
		return ""
	}
	return b.String() + "\n"
}

// Step is one item of a Steps list.
type Step struct {
	Title string // text
	Text  string // text, after the title
	Done  bool
}

// Steps is a checklist of progress: done steps are checked, the first open
// step is marked as current, and the rest are open circles.
func Steps(steps ...Step) string {
	var b strings.Builder
	current := true
	for _, s := range steps {
		icon := ""
		switch {
		case s.Done:
			icon = IconLabel("check-circle", "done")
		case current:
			icon = IconLabel("arrow-right-circle", "current")
			current = false
		default:
			icon = IconLabel("circle", "to do")
		}
		line := icon + " " + Bold(s.Title)
		if t := Text(s.Text); t != "" {
			line += " " + t
		}
		b.WriteString("- " + line + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	return b.String() + "\n"
}
