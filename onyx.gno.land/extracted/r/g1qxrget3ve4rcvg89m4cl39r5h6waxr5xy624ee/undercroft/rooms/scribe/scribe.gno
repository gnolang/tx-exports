// Package scribe is the Scribe's Alcove: every visitor may leave one line on
// the wall. The last eight stay legible; writing again moves your line up.
package scribe

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

const keep = 8

type alcove struct{}

type line struct {
	who  address
	by   string // escaped handle
	text string // escaped
	at   int64
}

var (
	wall    []line // oldest first, at most keep
	written int
)

func (alcove) Look(v *undercroft.Visit) string {
	var b strings.Builder
	b.WriteString("A narrow alcove lit by a stub of candle. Chalk lines cover the wall, the old ones rubbed away by elbows.")
	if len(wall) == 0 {
		b.WriteString("\n\nThe wall is bare. **write** the first line.")
		return b.String()
	}
	b.WriteString("\n\n")
	for i := len(wall) - 1; i >= 0; i-- {
		l := wall[i]
		b.WriteString("- “" + l.text + "” — _" + l.by + "_\n")
	}
	b.WriteString("\n_" + strconv.Itoa(written) + " lines written here, " + strconv.Itoa(len(wall)) + " still legible._")
	return b.String()
}

func (alcove) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "write" {
		return "There is only chalk here. Try **write** and a line."
	}
	if arg == "" {
		return "You lift the chalk and hesitate. **write** needs words."
	}
	l := line{who: v.Player(), by: sanitize.InlineText(v.Handle()), text: sanitize.InlineText(arg), at: v.Height()}
	// edit in place: your older line moves to the top, the oldest falls off
	at := -1
	for i := range wall {
		if wall[i].who == l.who {
			at = i
			break
		}
	}
	switch {
	case at >= 0:
		copy(wall[at:], wall[at+1:])
		wall[len(wall)-1] = l
	case len(wall) < keep:
		wall = append(wall, l)
	default:
		copy(wall, wall[1:])
		wall[keep-1] = l
	}
	written++
	return "You write it in careful capitals. It is the newest line on the wall."
}

func (alcove) Verbs() []string { return []string{"write"} }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), -1, 0, "Scribe's Alcove", "Leave one line on the wall.", alcove{})
}
