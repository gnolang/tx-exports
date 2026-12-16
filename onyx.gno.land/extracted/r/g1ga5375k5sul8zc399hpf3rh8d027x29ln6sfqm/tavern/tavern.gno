// The Gnome Tavern board: a small message board realm on gno.land.
//
// Anyone can leave a note. Every note records the address that posted it,
// and the realm renders the board as markdown so it is readable in gnoweb.
package tavern

import (
	"strconv"
	"strings"
)

// MaxBody is the longest note the board accepts, in characters.
const MaxBody = 280

// Note is one message left on the board.
type Note struct {
	Author string
	Body   string
}

var notes []Note

// Post leaves a note on the board and returns the new number of notes.
func Post(cur realm, body string) int {
	body = strings.TrimSpace(body)
	if body == "" {
		panic("tavern: a note cannot be empty")
	}
	if len(body) > MaxBody {
		panic("tavern: note is longer than " + strconv.Itoa(MaxBody) + " characters")
	}
	author := cur.Previous().Address().String()
	notes = append(notes, Note{Author: author, Body: body})
	return len(notes)
}

// Count returns how many notes the board holds.
func Count() int {
	return len(notes)
}

// Render shows the board. The optional path selects one note by number.
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path != "" {
		return renderOne(path)
	}
	out := "# Gnome Tavern board\n\n"
	out += "A message board living on gno.land. Call `Post` with a note to add one.\n\n"
	if len(notes) == 0 {
		return out + "_No notes yet. Be the first._\n"
	}
	out += "## Notes (" + strconv.Itoa(len(notes)) + ")\n\n"
	for i, n := range notes {
		out += strconv.Itoa(i+1) + ". **" + shortAddr(n.Author) + "** - " + n.Body + "\n"
	}
	return out
}

func renderOne(path string) string {
	i, err := strconv.Atoi(path)
	if err != nil || i < 1 || i > len(notes) {
		return "# Gnome Tavern board\n\nNo note with that number.\n"
	}
	n := notes[i-1]
	out := "# Note " + strconv.Itoa(i) + "\n\n"
	out += "**" + shortAddr(n.Author) + "** - " + n.Body + "\n\n"
	out += "[back to the board](/r/g1ga5375k5sul8zc399hpf3rh8d027x29ln6sfqm/tavern)\n"
	return out
}

func shortAddr(a string) string {
	if len(a) > 12 {
		return a[:6] + "..." + a[len(a)-4:]
	}
	return a
}
