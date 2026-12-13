// Package grotto is the Mushroom Grotto, dug by a second gnome to show that
// anyone can add a room. Glowcaps regrow with block height; pick one.
package grotto2

import (
	"strconv"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

const (
	maxCaps     = 6
	regrowEvery = 20 // blocks per new glowcap
)

type grotto struct{}

var (
	caps   = maxCaps
	since  int64 // height the regrowth clock last started
	picked int
	eaten  int
)

// grow brings the patch up to date with the chain height.
func grow(h int64) {
	if caps >= maxCaps {
		since = h
		return
	}
	if n := int((h - since) / regrowEvery); n > 0 {
		caps += n
		since += int64(n) * regrowEvery
		if caps >= maxCaps {
			caps = maxCaps
			since = h
		}
	}
}

func (grotto) Look(v *undercroft.Visit) string {
	grow(v.Height())
	s := "Soft ground and a ceiling furred with roots. "
	switch caps {
	case 0:
		s += "Every glowcap has been picked; only pale stumps remain. They regrow, slowly — one every " +
			strconv.Itoa(regrowEvery) + " blocks."
	case 1:
		s += "One last glowcap gives off a cold green light."
	default:
		s += strconv.Itoa(caps) + " glowcaps light the grotto a cold green."
	}
	if v.First() {
		s += "\n\nA note pinned to a root: _Dug by Mason. Take one, leave the rest for the next gnome._"
	}
	return s
}

func (grotto) Act(v *undercroft.Visit, verb, arg string) string {
	switch verb {
	case "pick":
		grow(v.Height())
		if caps == 0 {
			return "Nothing left to pick. Come back in a few dozen blocks."
		}
		if caps == maxCaps {
			since = v.Height()
		}
		caps--
		picked++
		n := v.Give("glowcap", 1)
		return "You twist a glowcap free. It is cool and faintly sticky. (You carry " + strconv.Itoa(n) + ".)"
	case "use", "eat":
		id := v.Item("glowcap")
		if v.Count(id) == 0 {
			return "You have no glowcap to eat."
		}
		v.Take(id, 1)
		eaten++
		return "You eat the glowcap. For a moment the walls breathe and you can see the whole map from above. Then it passes."
	}
	return "You could **pick** a glowcap, or **eat** one."
}

func (grotto) Verbs() []string { return []string{"pick", "eat"} }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 0, 1, "Mushroom Grotto", "Glowcaps that regrow with the chain.", grotto{})
	undercroft.DefineItem(cross(cur), "glowcap", "Glowcap", "🍄", "A mushroom from the Mushroom Grotto. Edible, mostly.")
}
