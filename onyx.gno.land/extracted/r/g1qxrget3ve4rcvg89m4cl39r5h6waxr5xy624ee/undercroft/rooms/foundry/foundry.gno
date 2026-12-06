// Package foundry is the Brass Foundry: heat the furnace on three separate
// blocks and it casts you the Brass Key that the Clockwork Door wants.
package foundry

import (
	"strconv"

	"gno.land/p/nt/avl/v0"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

const pullsNeeded = 3

type foundry struct{}

type heat struct {
	pulls int
	last  int64
}

var (
	heats = avl.NewTree() // player address -> *heat
	cast  int             // keys cast, ever
)

func (foundry) Look(v *undercroft.Visit) string {
	if v.Has(Key()) {
		return "The furnace has cooled to a sulk. Your brass key is still warm in your pocket.\n\n" +
			"_Keys cast here so far: " + strconv.Itoa(cast) + "._"
	}
	h := heatOf(v)
	s := "A squat furnace breathes through a cracked grate. A lever as long as your arm drives the bellows. " +
		"A tin sign reads: _THREE BREATHS, THREE BLOCKS. NO RUSHING THE BRASS._"
	if h.pulls > 0 {
		s += "\n\nThe coals remember you: " + strconv.Itoa(h.pulls) + "/" + strconv.Itoa(pullsNeeded) + " breaths."
	}
	return s
}

func (foundry) Act(v *undercroft.Visit, verb, arg string) string {
	switch verb {
	case "pull", "pull lever", "lever":
		if v.Has(Key()) {
			return "The lever will not move. The foundry casts one key per pair of hands."
		}
		h := heatOf(v)
		if h.last == v.Height() {
			return "The bellows are still full. Wait for the next block and pull again."
		}
		h.pulls++
		h.last = v.Height()
		if h.pulls < pullsNeeded {
			return "Whoomph. The coals go from red to orange. (" + strconv.Itoa(h.pulls) + "/" + strconv.Itoa(pullsNeeded) + ")"
		}
		h.pulls = 0
		cast++
		v.Give("key", 1)
		v.Say("A brass key drops into the quench tank with a hiss. You fish it out.")
		return "The furnace roars white, then falls quiet."
	}
	return "The foundry only understands the lever. Try **pull**."
}

func (foundry) Verbs() []string { return []string{"pull"} }

func heatOf(v *undercroft.Visit) *heat {
	k := v.Player().String()
	if got := heats.Get(k); got != nil {
		return got.(*heat)
	}
	h := &heat{}
	heats.Set(k, h)
	return h
}

// ID is this room's number in the Undercroft.
var ID int

// Key is the full id of the Brass Key, for other rooms to check.
func Key() string {
	return undercroft.ItemID("gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/foundry", "key")
}

// Cast is how many keys this foundry has made.
func Cast() int { return cast }

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 1, 0, "Brass Foundry", "Three breaths of the bellows cast a brass key.", foundry{})
	undercroft.DefineItem(cross(cur), "key", "Brass Key", "🗝", "Cast in the Brass Foundry. The Clockwork Door listens for it.")
}
