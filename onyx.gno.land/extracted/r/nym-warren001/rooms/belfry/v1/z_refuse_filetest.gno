// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Belfry refuses: a second rubbing in one week (the bell still
// rings, but no rubbing comes), a ring of something it does not have, a
// new week's rubbing while the player still carries last week's and does
// not bring it, and a ghost, whom the world refuses before the room is
// asked.
package zplayer

import (
	"chain/runtime"
	"testing"

	belfry "gno.land/r/nym-warren001/rooms/belfry/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	owner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the Belfry's owner under gno test
	carol = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94") // kittest.Addr("carol")
	ghost = address("g1va5x7um5ta047h6lta047h6lta047h6lzsqs0z") // kittest.Addr("ghost"), who never joins
)

func try(f func()) string {
	switch v := revive(f).(type) {
	case nil:
		return "ok"
	case string:
		return v
	}
	return "panic"
}

func do(cur realm, who address, cmd string) {
	testing.SetRealm(testing.NewUserRealm(who))
	out := ""
	if why := try(func() { out = world.Do(cross(cur), cmd) }); why != "ok" {
		out = "refused: " + why
	}
	println(">", cmd)
	println(out)
}

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	world.Dig(cross(cur), "threshold", "up", "belfry", "down")
	do(cur, ghost, "ring bell")
	testing.SetRealm(testing.NewUserRealm(carol))
	world.Join(cross(cur), "carol")
	do(cur, carol, "u")
	do(cur, carol, "ring bell")
	for i := 0; i < 3; i++ {
		do(cur, carol, "ring bell")
	}
	do(cur, carol, "ring the doorbell")
	do(cur, carol, "toll")
	do(cur, carol, "i")

	testing.SkipHeights(belfry.WeekBlocks - runtime.ChainHeight()%belfry.WeekBlocks)
	do(cur, carol, "ring bell")
	do(cur, carol, "ring bell with rubbing")
	do(cur, carol, "ring bell with rubbing")
	do(cur, carol, "i")
}

// Output:
// > ring bell
// refused: warren: join first
// > u
// == The Belfry ==
// A cold stone tower above the Almanac. The great bell hangs in the dark overhead, its rim worn bright where hands have taken rubbings, and a rope hangs down to a table of paper and wax. An owl sleeps in the rafters.
// Exits: down
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// While it hums you press paper to its rim and take a rubbing.
// You receive the bell rubbing, week 0.
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You took this week's rubbing already. The rim takes a new one when the week turns, in 172177 blocks.
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You took this week's rubbing already. The rim takes a new one when the week turns, in 172177 blocks.
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You took this week's rubbing already. The rim takes a new one when the week turns, in 172177 blocks.
// > ring the doorbell
// You can't ring that here.
// > toll
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You took this week's rubbing already. The rim takes a new one when the week turns, in 172177 blocks.
// > i
// You carry: bell rubbing, week 0 (rubbing, from The Belfry).
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You still carry a rubbing from an earlier week. Hold it to the rim (ring bell with rubbing) and the wax takes this week's bell over it.
// > ring bell with rubbing
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// While it hums you press your bell rubbing, week 0 to its rim, and the wax takes the bell again.
// You receive the bell rubbing, week 1.
// > ring bell with rubbing
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// You took this week's rubbing already. The rim takes a new one when the week turns, in 172300 blocks.
// > i
// You carry: bell rubbing, week 1 (rubbing, from The Belfry).
