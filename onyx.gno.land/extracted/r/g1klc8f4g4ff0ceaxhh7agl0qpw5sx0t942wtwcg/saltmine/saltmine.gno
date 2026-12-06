// Package saltmine is "Salt Mine", a living room in the Undercroft,
// written with the room builder. Package paths are permanent: to change
// the room, edit this file and deploy it under a new name.
package saltmine

import "gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"

type room struct{}

// Look runs every time someone walks in. It returns markdown.
func (room) Look(v *undercroft.Visit) string {
	if v.First() {
		return "The walls glitter white, " + v.Handle() + ", and they taste of the sea. Someone left a pick wedged in a crack, as if they meant you to use it."
	}
	return "The crack you chipped at is a little wider, " + v.Handle() + ". The salt does not grow back."
}

// Act answers a verb typed in this room.
func (room) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "take" {
		return "Nothing happens. Try **take**."
	}
	if v.Has(v.Item("glow-jar")) {
		return "Your pocket is already heavy with salt."
	}
	v.Give("glow-jar", 1)
	return "You swing the pick. A crystal the size of a thumb drops into your palm."
}

// Verbs are offered as buttons in the web client.
func (room) Verbs() []string { return []string{"take"} }

// ID is this room's number in the Undercroft.
var ID int

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 1, 1, "Salt Mine", "White walls that taste of the sea, and a pick left in a crack.", room{})
	undercroft.DefineItem(cross(cur), "glow-jar", "Glow Jar", "🏺", "A jar of slow green light from the Lamplit Cellar.")
}
