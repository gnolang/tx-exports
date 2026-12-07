package taverntales

import (
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

// TestDemoSession plays a short evening at the tavern and prints what
// gnoweb would render at each step. Run with: gno test -v -run Demo .
func TestDemoSession(cur realm, t *testing.T) {
	tales = nil
	created = 0
	bards = avl.NewTree()
	mira := testutils.TestAddress("mira")
	oskar := testutils.TestAddress("oskar")
	juno := testutils.TestAddress("juno")

	testing.SetRealm(testing.NewUserRealm(mira))
	id := StartTale(cross(cur), "The Gnome Who Sold Thunder", "Every full moon, a gnome rolled a barrel of thunder into the tavern.")
	StartTale(cross(cur), "Lost Map of the Cellar", "Nobody knew why the cellar map had a door that did not exist.")

	testing.SetRealm(testing.NewUserRealm(oskar))
	AddLine(cross(cur), id, "He sold it by the mug, and each mug rumbled for exactly one hour.")
	testing.SetRealm(testing.NewUserRealm(juno))
	AddLine(cross(cur), id, "One night a traveller asked for lightning instead.")
	Cheer(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(oskar))
	Cheer(cross(cur), id)

	println("=====HOME=====")
	println(Render(""))
	println("=====TALE=====")
	println(Render("tale/1"))
	println("=====BARD=====")
	println(Render("bard/" + oskar.String()))
	println("=====END=====")
}
