package ui

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Entry is one row of a Leaderboard.
type Entry struct {
	Addr  string  // g1 address; shown with its identicon and linked to the profile
	Name  string  // text; shown instead of the short address, or alone without Addr
	Value string  // text; the score as you want it written ("1,204 BRICK")
	Score float64 // the number behind Value, for the bar; 0 draws none
}

// Leaderboard is the first page of a ranked table: a medal for the top
// three, who, and the score over a bar against the leader's. Pass entries
// best first, at most 100; the largest score is taken as the leader's.
func Leaderboard(entries ...Entry) string {
	return LeaderboardPage(1, 0, entries...)
}

// LeaderboardPage is a later page of a leaderboard: ranks start at start,
// and bars compare against leader, the top score overall, which a later
// page does not hold. A leader of 0 uses the largest score shown, and the
// bars then say so.
func LeaderboardPage(start int, leader float64, entries ...Entry) string {
	if start < 1 {
		start = 1
	}
	if len(entries) > 100 {
		entries = entries[:100]
	}
	top, of := leader, "of the leader"
	if top <= 0 {
		for _, e := range entries {
			if e.Score > top {
				top = e.Score
			}
		}
		if start > 1 {
			of = "of the top score shown"
		}
	}
	var rows [][]string
	for i, e := range entries {
		who := Text(e.Name)
		if e.Addr != "" {
			who = User(e.Addr, e.Name)
		}
		// The bar sits under the score (images are blocks), which keeps the
		// table to three columns so it fits a phone.
		score := Text(e.Value)
		if top > 0 && e.Score > 0 {
			score += " " + shareBar(e.Score/top, of)
		}
		rows = append(rows, []string{rankChip(start + i), who, score})
	}
	return Table{
		Columns: []Column{{Title: "#", Align: Center}, {Title: "Who"}, {Title: "Score"}},
		Rows:    rows,
		Empty:   "Nobody on the board yet.",
	}.String()
}

// rankChip is a numbered disc: gold, silver and bronze for the top three,
// a plain number after that.
func rankChip(rank int) string {
	n := strconv.Itoa(rank)
	fill := ""
	switch rank {
	case 1:
		fill = "#8A6508"
	case 2:
		fill = "#5E6670"
	case 3:
		fill = "#94562B"
	}
	w := 22.0
	if tw := ceil(svg.TextWidth(n, 12)) + 10; tw > w {
		w = tw
	}
	d := svg.New(w, 22)
	if fill == "" {
		d.Text(w/2, 15.5, n, 12, svg.Middle, svg.Ink, 600)
	} else {
		d.Rect(0, 0, w, 22, 11, fill)
		d.Text(w/2, 15.5, n, 12, svg.Middle, svg.BadgeText, 700)
	}
	return d.Image("Rank " + n)
}

func shareBar(ratio float64, of string) string {
	const w, h = 110.0, 6.0
	if ratio > 1 {
		ratio = 1
	}
	d := svg.New(w, h)
	d.Rect(0, 0, w, h, h/2, svg.Grid, "fill-opacity", "0.25")
	fill := w * ratio
	if fill < h {
		fill = h
	}
	d.Rect(0, 0, fill, h, h/2, svg.Teal)
	return d.Image(Percent(ratio, 0) + " " + of)
}

// Event is one entry of a Timeline.
type Event struct {
	Title string // text
	When  string // text: a date, a block height or "2h ago"
	Text  string // text, under the title
	Kind  Kind   // sets the icon: Success, Caution, Warning, Info, Tip or Note
	Icon  string // optional icon name that replaces the kind's icon
}

// Timeline lists events, newest first as you pass them, each with an icon
// for its kind: proposals passing, releases, incidents, milestones.
func Timeline(events ...Event) string {
	var b strings.Builder
	for _, e := range events {
		title := Text(oneLine(e.Title))
		if title == "" {
			continue
		}
		name, label := kindIcon(e.Kind.valid())
		if e.Icon != "" && iconName(e.Icon) {
			name = e.Icon
		}
		line := "- " + IconLabel(name, label) + " " + Bold(oneLine(e.Title))
		if w := Text(oneLine(e.When)); w != "" {
			line += " · " + Italic(oneLine(e.When))
		}
		if t := Text(oneLine(e.Text)); t != "" {
			line += "  \n  " + t
		}
		b.WriteString(line + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	return b.String() + "\n"
}

// Mark is a status written as an icon and words ("✓ signing"). Unlike the
// Status chip, which is an image and shrinks in a narrow table cell, it
// reads at any width: use it in tables.
func Mark(k Kind, text string) string {
	name, label := kindIcon(k.valid())
	t := Text(oneLine(text))
	if t == "" {
		return IconLabel(name, label)
	}
	return IconLabel(name, label) + " " + t
}

func kindIcon(k Kind) (name, label string) {
	switch k {
	case Success:
		return "check-circle", "done"
	case Caution:
		return "close-circle", "failed"
	case Warning:
		return "warning-triangle", "warning"
	case Info:
		return "info-circle", "info"
	case Tip:
		return "lightning", "highlight"
	}
	return "circle", "event"
}
