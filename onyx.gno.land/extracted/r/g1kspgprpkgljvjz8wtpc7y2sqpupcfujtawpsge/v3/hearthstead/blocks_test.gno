package hearthstead

import (
	"testing"
	"time"
)

func TestPlaceAndBreakBlocks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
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

	// Solid blocks stop walking; paths and doors do not.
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

	// New v3 sandbox blocks: wood wall, door, campfire, and custom readable sign!
	PlaceBlock(cross(cur), "wood wall", 8, 7)
	PlaceBlock(cross(cur), "door", 8, 6)
	Walk(cross(cur), 8, 6) // doors are walkable!
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 8, 7) })
	PlaceSign(cross(cur), "Alice's Cabin!", 9, 6)
	mustAbort(t, "plain ASCII", func() { PlaceSign(cross(cur), "<script>", 9, 5) })
	mustHave(t, Render("api/live/alice"), `"Alice's Cabin!"`)

	// Visitors cannot build on someone else's island.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	Visit(cross(cur), "Alice")
	mustAbort(t, "go home", func() { PlaceBlock(cross(cur), "fence", 6, 7) })
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 7, 8) }) // Alice's tree
	noNegatives(t)
}

func TestValleySandboxBlocksBridgesAndAntiGrief(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 50, Stone: 50, Gold: 10})

	// Build a cabin wall, door, torch, campfire and sign right in the shared valley!
	PlaceBlock(cross(cur), "wood wall", hx+1, hy)
	PlaceBlock(cross(cur), "door", hx+1, hy+1)
	PlaceBlock(cross(cur), "campfire", hx-1, hy)
	PlaceSign(cross(cur), "Welcome to Village Square", hx, hy+1)

	// Solid valley block stops Walk; door & sign are walkable!
	mustAbort(t, "block stands in the way", func() { Walk(cross(cur), hx+1, hy) })
	Walk(cross(cur), hx+1, hy+1)
	// Cannot propose a town building on top of a placed valley block.
	mustAbort(t, "already has a placed block", func() { Propose(cross(cur), "House", hx+1, hy) })

	// Anti-grief: Bob cannot break Alice's valley block!
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	place(bob, hx, hy)
	mustAbort(t, "only Alice can break", func() { BreakBlock(cross(cur), hx+1, hy) })

	// Wood floor on water creates an instant walkable bridge!
	wx, wy := findTile(func(x, y int) bool {
		return terrainAt(x, y) == TWater && inWorld(x-1, y) && walkable(terrainAt(x-1, y))
	})
	place(bob, wx-1, wy)
	mustAbort(t, "only wood floor", func() { PlaceBlock(cross(cur), "stone wall", wx, wy) })
	PlaceBlock(cross(cur), "wood floor", wx, wy)
	Walk(cross(cur), wx, wy) // walked right onto the plank bridge!

	// Owner breaks their own block and receives 100% refund.
	testing.SetRealm(testing.NewUserRealm(alice))
	wBefore := villagers[alice].Res[Wood]
	BreakBlock(cross(cur), hx+1, hy)
	eq(t, "valley wood wall refund", villagers[alice].Res[Wood], wBefore+2)
	mustHave(t, Render("api/live/alice"), `"vblocks":[`, `"Welcome to Village Square"`, `"parts":[0,0,0]`, `"tools":[0,0,0,0]`)
	noNegatives(t)
}
