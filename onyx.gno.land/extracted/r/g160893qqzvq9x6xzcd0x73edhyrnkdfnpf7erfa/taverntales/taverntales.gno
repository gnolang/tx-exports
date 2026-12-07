// Package taverntales is a collaborative storytelling realm for Gno.land.
//
// Anyone can open a tale with a title and an opening line. Other patrons of
// the tavern then take turns adding one line each. The same storyteller may
// never write two lines in a row, so every tale is a real group effort.
// When a tale reaches MaxLines it is sealed as a finished story, and readers
// can cheer for the tales they enjoy. Everything renders directly in gnoweb.
package taverntales

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxTitleLen = 64
	MaxLineLen  = 280
	MaxLines    = 12
)

const (
	ErrEmptyTitle     = "title must not be empty"
	ErrTitleTooLong   = "title is too long (max 64 characters)"
	ErrEmptyLine      = "line must not be empty"
	ErrLineTooLong    = "line is too long (max 280 characters)"
	ErrNoSuchTale     = "no tale with that id"
	ErrTaleFinished   = "this tale is already finished"
	ErrSameTeller     = "you wrote the last line; let another storyteller continue"
	ErrAlreadyCheered = "you already cheered for this tale"
)

// Line is one contribution to a tale.
type Line struct {
	Author address
	Text   string
	Height int64
}

// Tale is a collaborative story.
type Tale struct {
	ID      int
	Title   string
	Creator address
	Lines   []Line
	Cheers  int
	cheered *avl.Tree // address -> bool
}

// Finished reports whether the tale has reached MaxLines.
func (t *Tale) Finished() bool { return len(t.Lines) >= MaxLines }

var (
	tales   []*Tale
	bards   = avl.NewTree() // address -> int (lines written)
	created int
)

// StartTale opens a new tale. The opening line counts as the first line.
// It returns the new tale's id.
func StartTale(cur realm, title, opening string) int {
	caller := cur.Previous().Address()
	title = clean(title)
	if title == "" {
		panic(ErrEmptyTitle)
	}
	if len(title) > MaxTitleLen {
		panic(ErrTitleTooLong)
	}
	opening = mustLine(opening)

	created++
	t := &Tale{
		ID:      created,
		Title:   title,
		Creator: caller,
		cheered: avl.NewTree(),
	}
	t.Lines = append(t.Lines, Line{Author: caller, Text: opening, Height: runtime.ChainHeight()})
	tales = append(tales, t)
	bump(caller)
	chain.Emit("TaleStarted", "id", strconv.Itoa(t.ID), "author", caller.String())
	return t.ID
}

// AddLine appends one line to an open tale.
func AddLine(cur realm, id int, text string) {
	caller := cur.Previous().Address()
	t := mustTale(id)
	if t.Finished() {
		panic(ErrTaleFinished)
	}
	if t.Lines[len(t.Lines)-1].Author == caller {
		panic(ErrSameTeller)
	}
	text = mustLine(text)
	t.Lines = append(t.Lines, Line{Author: caller, Text: text, Height: runtime.ChainHeight()})
	bump(caller)
	chain.Emit("LineAdded", "id", strconv.Itoa(id), "author", caller.String())
	if t.Finished() {
		chain.Emit("TaleFinished", "id", strconv.Itoa(id))
	}
}

// Cheer gives a tale one cheer. Each address can cheer a tale once.
func Cheer(cur realm, id int) {
	caller := cur.Previous().Address()
	t := mustTale(id)
	if t.cheered.Has(caller.String()) {
		panic(ErrAlreadyCheered)
	}
	t.cheered.Set(caller.String(), true)
	t.Cheers++
	chain.Emit("Cheered", "id", strconv.Itoa(id), "by", caller.String())
}

// --- read-only helpers ---

// TaleCount returns how many tales exist.
func TaleCount() int { return len(tales) }

// LineCount returns how many lines a tale has.
func LineCount(id int) int { return len(mustTale(id).Lines) }

// CheerCount returns a tale's cheers.
func CheerCount(id int) int { return mustTale(id).Cheers }

// LinesBy returns how many lines an address has written across all tales.
func LinesBy(addr address) int {
	v := bards.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// --- internals ---

func mustTale(id int) *Tale {
	if id < 1 || id > len(tales) {
		panic(ErrNoSuchTale)
	}
	return tales[id-1]
}

func mustLine(s string) string {
	s = clean(s)
	if s == "" {
		panic(ErrEmptyLine)
	}
	if len(s) > MaxLineLen {
		panic(ErrLineTooLong)
	}
	return s
}

func bump(addr address) {
	bards.Set(addr.String(), LinesBy(addr)+1)
}

// clean trims whitespace and collapses newlines so one call is one line.
func clean(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}
