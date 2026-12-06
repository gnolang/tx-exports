// Package lanternwall is a small on-chain message wall for the tavern:
// visitors pin short notes ("lanterns") to the wall, other visitors can
// cheer a note once, and authors can take their own notes down again.
//
// The realm is deliberately self-contained: no imports beyond the core
// library, no coins, no admin. Every rule is enforced in this file.
package lanternwall

import (
	"strconv"
	"strings"
	"time"
)

// maxTextLen bounds a single note, counted in bytes.
const maxTextLen = 280

// Note is one lantern pinned to the wall.
type Note struct {
	ID        uint64
	Author    address
	Text      string
	CreatedAt time.Time
	Cheers    int
	Removed   bool

	cheeredBy map[string]bool // addresses that already cheered this note
}

var (
	notes  []*Note
	nextID uint64
)

// PinNote pins a new note to the wall and returns its ID.
// The caller becomes the note's author.
func PinNote(cur realm, text string) uint64 {
	author := cur.Previous().Address()
	text = strings.TrimSpace(text)
	if len(text) == 0 {
		panic("lanternwall: note text is empty")
	}
	if len(text) > maxTextLen {
		panic("lanternwall: note text exceeds 280 bytes")
	}
	nextID++
	n := &Note{
		ID:        nextID,
		Author:    author,
		Text:      text,
		CreatedAt: time.Now(),
		cheeredBy: make(map[string]bool),
	}
	notes = append(notes, n)
	return n.ID
}

// Cheer adds one cheer to a note and returns the note's new cheer count.
// A visitor can cheer a given note only once, and never their own note.
func Cheer(cur realm, id uint64) int {
	caller := cur.Previous().Address()
	n := findNote(id)
	if n == nil || n.Removed {
		panic("lanternwall: note not found")
	}
	if n.Author == caller {
		panic("lanternwall: cannot cheer your own note")
	}
	key := string(caller)
	if n.cheeredBy[key] {
		panic("lanternwall: already cheered this note")
	}
	n.cheeredBy[key] = true
	n.Cheers++
	return n.Cheers
}

// TakeDown removes a note from the wall. Only its author can do this.
func TakeDown(cur realm, id uint64) {
	caller := cur.Previous().Address()
	n := findNote(id)
	if n == nil || n.Removed {
		panic("lanternwall: note not found")
	}
	if n.Author != caller {
		panic("lanternwall: only the author can take down a note")
	}
	n.Removed = true
}

// NoteCount returns how many notes are currently on the wall.
func NoteCount() int {
	count := 0
	for _, n := range notes {
		if !n.Removed {
			count++
		}
	}
	return count
}

// TotalCheers returns the sum of cheers over all visible notes.
func TotalCheers() int {
	total := 0
	for _, n := range notes {
		if !n.Removed {
			total += n.Cheers
		}
	}
	return total
}

// GetNote returns a one-line summary of a note, or an empty string.
func GetNote(id uint64) string {
	n := findNote(id)
	if n == nil || n.Removed {
		return ""
	}
	return "#" + strconv.FormatUint(n.ID, 10) +
		" by " + string(n.Author) +
		" — " + strconv.Itoa(n.Cheers) + " cheers — " + n.Text
}

func findNote(id uint64) *Note {
	for _, n := range notes {
		if n.ID == id {
			return n
		}
	}
	return nil
}

// Render draws the wall for gnoweb.
//
// "" renders the wall itself; "note/<id>" renders a single note.
func Render(path string) string {
	if path == "" {
		return renderWall()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "note" {
		if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil {
			return renderNote(id)
		}
	}
	return "# Lantern Wall\n\nUnknown page. Back to [the wall]().\n"
}

func renderWall() string {
	out := "# 🏮 Lantern Wall\n\n"
	out += "A tavern wall of short notes, pinned by visitors and kept on-chain. "
	out += "Pin your own lantern with `PinNote`, cheer the ones you like with `Cheer`, "
	out += "and take your own down again with `TakeDown`.\n\n"
	out += "**" + strconv.Itoa(NoteCount()) + " lanterns on the wall · " +
		strconv.Itoa(TotalCheers()) + " cheers given**\n"

	top := topByCheers(3)
	if len(top) > 0 {
		out += "\n## Brightest lanterns\n\n"
		for _, n := range top {
			out += noteLine(n) + "\n"
		}
	}

	out += "\n## The wall\n\n"
	if NoteCount() == 0 {
		out += "_The wall is empty. Be the first to pin a lantern._\n"
	}
	for i := len(notes) - 1; i >= 0; i-- {
		if notes[i].Removed {
			continue
		}
		out += noteLine(notes[i]) + "\n"
	}
	return out
}

func renderNote(id uint64) string {
	n := findNote(id)
	if n == nil || n.Removed {
		return "# Lantern Wall\n\nThis lantern is not on the wall.\n"
	}
	out := "# 🏮 Lantern #" + strconv.FormatUint(n.ID, 10) + "\n\n"
	out += "> " + cleanText(n.Text) + "\n\n"
	out += "- pinned by `" + string(n.Author) + "`\n"
	out += "- at " + n.CreatedAt.UTC().Format("2006-01-02 15:04 UTC") + "\n"
	out += "- cheers: " + strconv.Itoa(n.Cheers) + "\n"
	return out
}

func noteLine(n *Note) string {
	return "- 🏮 [#" + strconv.FormatUint(n.ID, 10) + "](note/" +
		strconv.FormatUint(n.ID, 10) + ") " + cleanText(n.Text) +
		" — `" + shortAddr(string(n.Author)) + "` · " +
		strconv.Itoa(n.Cheers) + " cheers"
}

// topByCheers returns up to k visible notes with the most cheers,
// keeping only notes with at least one cheer.
func topByCheers(k int) []*Note {
	var tops []*Note
	for _, n := range notes {
		if n.Removed || n.Cheers == 0 {
			continue
		}
		tops = append(tops, n)
	}
	// Small wall, simple selection sort, most cheers first.
	for i := 0; i < len(tops); i++ {
		for j := i + 1; j < len(tops); j++ {
			if tops[j].Cheers > tops[i].Cheers {
				tops[i], tops[j] = tops[j], tops[i]
			}
		}
	}
	if len(tops) > k {
		tops = tops[:k]
	}
	return tops
}

// cleanText makes user-supplied text safe to place inside rendered
// markdown: one line, no leading markdown control characters.
func cleanText(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.TrimSpace(s)
	for len(s) > 0 && (s[0] == '#' || s[0] == '>' || s[0] == '-' || s[0] == '*') {
		s = strings.TrimSpace(s[1:])
	}
	return s
}

func shortAddr(addr string) string {
	if len(addr) <= 13 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
