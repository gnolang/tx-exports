// Package door is the Clockwork Door: a Gate that opens only for someone
// carrying the Brass Key — an item minted by a different realm.
package door

import (
	"strconv"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/foundry"
)

type door struct{}

var (
	opened  int // times the door let someone through
	refused int // times it did not
	winds   int // turns of the crank, by everyone
)

func (door) Admit(v *undercroft.Visit) (bool, string) {
	if v.Has(foundry.Key()) {
		opened++
		v.Say("Your brass key hums. Forty gears agree with it, one after another.")
		return true, ""
	}
	refused++
	return false, "It is a wall of gears with a keyhole shaped like a brass key. The Brass Foundry, west of here, casts them."
}

func (door) Look(v *undercroft.Visit) string {
	s := "You stand inside the door itself: a hollow drum of gears, each tooth worn bright. " +
		"The mechanism has opened " + strconv.Itoa(opened) + " times and refused " + strconv.Itoa(refused) + ". " +
		"Further east, something heavy waits."
	if v.First() {
		s += "\n\nA crank sticks out of the wall at waist height. It looks like it wants to be wound."
	}
	return s
}

func (door) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "wind" && verb != "crank" {
		return "The gears ignore that. You could **wind** the crank."
	}
	winds++
	hour := int(v.Height() % 12)
	if hour == 0 {
		hour = 12
	}
	return "Tick… tick… The door chimes " + strconv.Itoa(hour) + " — it keeps block time, not sun time. " +
		"(Wound " + strconv.Itoa(winds) + " times.)"
}

func (door) Verbs() []string { return []string{"wind"} }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 2, 0, "Clockwork Door", "Only a brass key turns it.", door{})
}
