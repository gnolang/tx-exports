package hearthstead

import (
	"testing"
	"time"
)

func TestPlaceAndBreakBlocks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	mustAbort(t, "go home", func() { PlaceBlock(cross(cur), "fence", 5, 7) })
	GoHome(cross(cur))
	v := villagers[alice]
	wood := v.Res[Wood]

	mustAbort(t, "unknown block", func() { PlaceBlock(cross(cur), "castle", 5, 7) })
	mustAbort(t, "stand within", func() { PlaceBlock(cross(cur), "fence", 2, 2) })
	mustAbort(t, "grass or sand", func() { PlaceBlock(cross(cur), "fence", 4, 9) })
	mustAbort(t, "jetty clear", func() { PlaceBlock(cross(cur), "fence", 6, 8) })
	PlaceBlock(cross(cur), "fence", 5, 7)
	eq(t, "wood after a fence", v.Res[Wood], wood-2)
	mustAbort(t, "already a block", func() { PlaceBlock(cross(cur), "path", 5, 7) })

	// Solid blocks stop walking; paths do not.
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 5, 7) })
	Walk(cross(cur), 5, 8)
	mustAbort(t, "standing there", func() { PlaceBlock(cross(cur), "stone wall", 5, 8) })
	PlaceBlock(cross(cur), "path", 7, 7)
	Walk(cross(cur), 7, 7)
	mustAbort(t, "block there", func() { BuyPlot(cross(cur), 5, 7) })

	mustHave(t, Render("api/live/alice"), `"blocks":[[5,7,0],[7,7,1]]`)
	eq(t, "place task", taskProgress(v, TaskPlace, time.Now()), 2)

	// Breaking gives everything back.
	BreakBlock(cross(cur), 5, 7)
	eq(t, "wood back", v.Res[Wood], wood)
	mustAbort(t, "no block there", func() { BreakBlock(cross(cur), 5, 7) })
	BuyPlot(cross(cur), 5, 7)
	PlaceBlock(cross(cur), "tree", 7, 8)

	// Visitors cannot build on someone else's island.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	Visit(cross(cur), "Alice")
	mustAbort(t, "go home", func() { PlaceBlock(cross(cur), "fence", 6, 7) })
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 7, 8) }) // Alice's tree
	noNegatives(t)
}
