// Package echo is the Echo Cellar: it repeats the last thing the previous
// visitor shouted, to whoever comes next.
package echo

import (
	"gno.land/p/nt/markdown/sanitize/v0"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

type cellar struct{}

var (
	last   string // last shout, escaped for markdown
	by     string // who shouted it, escaped
	shouts int
)

func (cellar) Look(v *undercroft.Visit) string {
	s := "A low barrel vault, wet stone, and a draught that carries every sound twice. "
	if last == "" {
		return s + "Nobody has shouted here yet. You could be the first: **shout** something."
	}
	return s + "As you step in, the walls give back a voice that is not yours:\n\n" +
		"“" + last + "” — _" + by + "_"
}

func (cellar) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "shout" {
		return "The cellar only repeats things. Try **shout** with something to say."
	}
	if arg == "" {
		return "You open your mouth and the cellar waits. Shout *something*."
	}
	last = sanitize.InlineText(arg)
	by = sanitize.InlineText(v.Handle())
	shouts++
	return "Your voice rolls off into the dark and does not come back. The next person down here will hear it."
}

func (cellar) Verbs() []string { return []string{"shout"} }

// Last is the most recent shout (markdown-escaped) — the Riddle Well below
// listens to it.
func Last() string { return last }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 0, -1, "Echo Cellar", "Says back what the last visitor shouted.", cellar{})
}
