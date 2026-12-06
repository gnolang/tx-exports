// Package nook is "Cartographer's Nook", a living room in the Undercroft,
// written with the room builder. Package paths are permanent: to change
// the room, edit this file and deploy it under a new name.
package nook

import "gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"

type room struct{}

// Look runs every time someone walks in. It returns markdown.
func (room) Look(v *undercroft.Visit) string {
	if v.First() {
		return "A drafting table fills the nook, its lamp hooded low. Pinned above it is the survey you have been walking, inked room by room as people dig. A card in neat capitals says: _Trace a copy, " + v.Handle() + ". One each. The rock does not mind._"
	}
	return "The lamp is still lit, " + v.Handle() + ". The survey on the wall has grown since you were last here. It always has."
}

// Act answers a verb typed in this room.
func (room) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "trace" {
		return "Nothing happens. Try **trace**."
	}
	if v.Has(v.Item("survey-rubbing")) {
		return "You already have a rubbing. The card says one each."
	}
	v.Give("survey-rubbing", 1)
	return "You lay a sheet over the survey and rub it with charcoal. Every room comes up grey and certain, even the ones nobody has visited."
}

// Verbs are offered as buttons in the web client.
func (room) Verbs() []string { return []string{"trace"} }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), -1, 1, "Cartographer's Nook", "A drafting table under a hooded lamp, and a stack of fresh rubbings.", room{})
	undercroft.DefineItem(cross(cur), "survey-rubbing", "Survey Rubbing", "📜", "A charcoal rubbing of the survey, traced in the Cartographer's Nook.")
}
