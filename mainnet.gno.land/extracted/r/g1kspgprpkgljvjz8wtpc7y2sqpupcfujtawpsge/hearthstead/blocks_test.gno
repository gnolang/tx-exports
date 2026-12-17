package hearthstead

import (
	"testing"
)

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
