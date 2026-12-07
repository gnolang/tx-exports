// Package taverntales implements Tavern Tales: a collaborative
// storytelling realm for the Gnome Tavern.
//
// Patrons sit around the fire and tell tales together, one line at a
// time. Anyone may open a new tale with a title and an opening line.
// Anyone else may continue it — but never twice in a row: the previous
// storyteller must hand the mug to someone else first. A tale is
// complete once it reaches maxLinesPerTale lines, and is then sealed
// forever. Every line is a real transaction and the whole book of
// tales is rendered by the realm itself on gnoweb.
//
// The realm holds no coins and moves no funds; it is a book, not a bank.
package taverntales

import (
	"strconv"
	"strings"
)

// Lines a tale needs before the tavern seals it as complete.
const maxLinesPerTale = 12

// Input limits, in bytes. They keep one patron from wallpapering the
// tavern with a whole novel in a single line.
const (
	maxTitleLen = 80
	maxLineLen  = 280
)

// Line is a single line of a tale, with its storyteller.
type Line struct {
	Author address
	Text   string
}

// Tale is one story being told around the fire.
type Tale struct {
	Title    string
	Opener   address
	Lines    []Line
	Complete bool
}

var (
	tales []*Tale

	// Storyteller leaderboard: how many lines each patron has told,
	// and the order in which patrons first spoke (for stable output).
	lineCounts  = map[address]int{}
	storyteller []address
)

// OpenTale starts a new tale with the caller as its first storyteller.
// The opening text becomes line 1. Returns the tale ID (1-based).
func OpenTale(cur realm, title, opening string) int {
	id, err := openTale(cur.Previous().Address(), title, opening)
	if err != "" {
		panic(err)
	}
	return id
}

// AddLine continues a tale. The caller must not be the author of the
// tale's most recent line — tales are told in turns. When the line
// brings the tale to maxLinesPerTale lines, the tale is sealed.
func AddLine(cur realm, taleID int, text string) {
	if err := addLine(cur.Previous().Address(), taleID, text); err != "" {
		panic(err)
	}
}

// TaleCount returns how many tales the tavern holds.
func TaleCount() int {
	return len(tales)
}

// LineCount returns how many lines a tale has, or 0 for an unknown tale.
func LineCount(taleID int) int {
	if taleID < 1 || taleID > len(tales) {
		return 0
	}
	return len(tales[taleID-1].Lines)
}

// Status reports "open", "complete", or "unknown" for a tale ID.
func Status(taleID int) string {
	if taleID < 1 || taleID > len(tales) {
		return "unknown"
	}
	if tales[taleID-1].Complete {
		return "complete"
	}
	return "open"
}

// TitleOf returns a tale's title, or "" for an unknown tale.
func TitleOf(taleID int) string {
	if taleID < 1 || taleID > len(tales) {
		return ""
	}
	return tales[taleID-1].Title
}

// LinesBy returns how many lines a patron has told across all tales.
func LinesBy(addr address) int {
	return lineCounts[addr]
}

// TopStoryteller returns the patron with the most lines told, and the
// count. Ties go to whoever reached the count first. Returns ("", 0)
// before anyone has spoken.
func TopStoryteller() (address, int) {
	var best address
	bestCount := 0
	for _, addr := range storyteller {
		if lineCounts[addr] > bestCount {
			best, bestCount = addr, lineCounts[addr]
		}
	}
	return best, bestCount
}

// openTale is the working core of OpenTale, split out so tests can
// exercise the guard rails directly: a Gno test cannot recover from a
// panic raised across a realm crossing, so the exported wrappers above
// panic on the error strings produced here.
func openTale(caller address, title, opening string) (int, string) {
	title = strings.TrimSpace(title)
	opening = strings.TrimSpace(opening)
	if len(title) == 0 || len(title) > maxTitleLen {
		return 0, "taverntales: title must be 1-80 characters"
	}
	if err := lineTextError(opening); err != "" {
		return 0, err
	}
	t := &Tale{Title: title, Opener: caller}
	t.Lines = append(t.Lines, Line{Author: caller, Text: opening})
	tales = append(tales, t)
	creditLine(caller)
	return len(tales), ""
}

func addLine(caller address, taleID int, text string) string {
	if taleID < 1 || taleID > len(tales) {
		return "taverntales: no tale with ID " + strconv.Itoa(taleID)
	}
	t := tales[taleID-1]
	if t.Complete {
		return "taverntales: that tale is complete and sealed"
	}
	text = strings.TrimSpace(text)
	if err := lineTextError(text); err != "" {
		return err
	}
	last := t.Lines[len(t.Lines)-1]
	if last.Author == caller {
		return "taverntales: you told the last line — pass the mug to another patron"
	}
	t.Lines = append(t.Lines, Line{Author: caller, Text: text})
	if len(t.Lines) >= maxLinesPerTale {
		t.Complete = true
	}
	creditLine(caller)
	return ""
}

func lineTextError(text string) string {
	if len(text) == 0 || len(text) > maxLineLen {
		return "taverntales: a line must be 1-280 characters"
	}
	return ""
}

func creditLine(addr address) {
	if lineCounts[addr] == 0 {
		storyteller = append(storyteller, addr)
	}
	lineCounts[addr]++
}
