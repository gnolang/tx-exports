// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Almanac refuses, and why it says so: an errand not yet done, a
// look-alike lens from the forger's stall, a copied rubbing and a copied
// leaf from the copyist's desk (right kind, right name, wrong realm), a
// rubbing of another week, and a second errand in one week. A refused
// present takes nothing and gives nothing. And a ghost, who has not
// joined, is refused by the world before the room is asked.
package zplayer

import (
	"chain/runtime"
	"testing"

	_ "gno.land/r/nym-warren001/fixtures/copyist/v1"
	_ "gno.land/r/nym-warren001/fixtures/forger/v1"
	almanac "gno.land/r/nym-warren001/rooms/almanac/v1"
	_ "gno.land/r/nym-warren001/rooms/belfry/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	owner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the rooms' and the fixtures' owner under gno test
	carol = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94") // kittest.Addr("carol")
	dave  = address("g1v3shve2lta047h6lta047h6lta047h6lel7d9l") // kittest.Addr("dave")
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

// do runs a command as who and prints what the world answers.
func do(cur realm, who address, cmd string) {
	testing.SetRealm(testing.NewUserRealm(who))
	out := ""
	if why := try(func() { out = world.Do(cross(cur), cmd) }); why != "ok" {
		out = "refused: " + why
	}
	println(">", cmd)
	println(out)
}

func toWeek(n int64) {
	testing.SkipHeights(n*almanac.WeekBlocks - runtime.ChainHeight())
}

func main(cur realm) {
	// The Threshold is open under gno test: its builder digs one way in,
	// and the rest from the Almanac, which the same account owns.
	testing.SetRealm(testing.NewUserRealm(owner))
	world.Dig(cross(cur), "threshold", "north", "almanac", "south")
	world.Dig(cross(cur), "almanac", "up", "belfry", "down")
	world.Dig(cross(cur), "almanac", "east", "copyist", "west")
	world.Dig(cross(cur), "almanac", "west", "forger", "east")

	do(cur, ghost, "present lens")
	testing.SetRealm(testing.NewUserRealm(carol))
	world.Join(cross(cur), "carol")
	testing.SetRealm(testing.NewUserRealm(dave))
	world.Join(cross(cur), "dave")
	do(cur, carol, "n")
	do(cur, carol, "present lens")
	do(cur, carol, "w")
	do(cur, carol, "buy lens")
	do(cur, carol, "e")
	do(cur, carol, "present lens")
	do(cur, carol, "e")
	do(cur, carol, "buy leaf")
	do(cur, carol, "buy rubbing")
	do(cur, carol, "w")
	do(cur, carol, "present lens and leaf")

	toWeek(1)
	do(cur, carol, "present rubbing")
	do(cur, carol, "u")
	do(cur, carol, "ring bell")
	do(cur, carol, "d")
	do(cur, carol, "present rubbing")
	do(cur, carol, "present rubbing")
	do(cur, dave, "n")
	do(cur, dave, "u")
	do(cur, dave, "ring bell")
	do(cur, dave, "d")

	toWeek(7)
	do(cur, dave, "present rubbing")
	do(cur, carol, "i")
	// What the world keeps for each in the Almanac, as the page reads it:
	// carol's one errand (a streak, now lapsed), and nothing for dave,
	// whose refused present changed nothing.
	do(cur, carol, "read almanac")
	do(cur, dave, "read almanac")
}

// Output:
// > present lens
// refused: warren: join first
// > n
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// > present lens
// The page for week 0 asks for a brass lens from the Tinker's Workshop.
// Still missing: a brass lens from the Tinker's Workshop. The tinker's bench is west of the Threshold, and grinds a lens for anyone who carries the library's silver feather. The Almanac keeps the lens: grind another when you need one.
// > w
// == The Forger's Stall ==
// A striped awning over a table of bargains. Everything here looks almost exactly like something else.
// Exits: east
// > buy lens
// The forger polishes a brass lens on a sleeve and hands it over.
// > e
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// > present lens
// That brass lens was made by gno.land/r/nym-warren001/fixtures/forger/v1. The page wants one from gno.land/r/nym-warren001/rooms/tinker/v1.
// > e
// == The Copyist's Desk ==
// A crowded desk under a green lamp, stacked with careful copies of other people's things.
// Exits: west
// > buy leaf
// The copyist tears a leaf from a blank almanac and writes on it.
// > buy rubbing
// The copyist hands you a rubbing, still smelling of fresh wax.
// > w
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// > present lens and leaf
// That brass lens was made by gno.land/r/nym-warren001/fixtures/forger/v1. The page wants one from gno.land/r/nym-warren001/rooms/tinker/v1.
// > present rubbing
// That bell rubbing, week 0 was made by gno.land/r/nym-warren001/fixtures/copyist/v1. The page wants one from gno.land/r/nym-warren001/rooms/belfry/v1.
// > u
// == The Belfry ==
// A cold stone tower above the Almanac. The great bell hangs in the dark overhead, its rim worn bright where hands have taken rubbings, and a rope hangs down to a table of paper and wax. An owl sleeps in the rafters.
// Exits: down
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// While it hums you press paper to its rim and take a rubbing.
// You receive the bell rubbing, week 1.
// > d
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// > present rubbing
// The Almanac takes the bell rubbing, week 1, and writes your name on the page for week 1.
// Your first week on the page.
// A leaf comes loose in your hand: leaf of week 1, streak 1.
// > present rubbing
// Your name is on this week's page already. The page turns in 172300 blocks.
// > n
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// Here: carol.
// Earlier here:
// » carol brings the Almanac its errand for week 1. Streak: 1.
// carol solved The Almanac.
// > u
// == The Belfry ==
// A cold stone tower above the Almanac. The great bell hangs in the dark overhead, its rim worn bright where hands have taken rubbings, and a rope hangs down to a table of paper and wax. An owl sleeps in the rafters.
// Exits: down
// Earlier here:
// » carol hauls on the rope, and the great bell booms overhead.
// > ring bell
// You haul on the rope. High above, the great bell booms, and the tower hums with it.
// While it hums you press paper to its rim and take a rubbing.
// You receive the bell rubbing, week 1.
// > d
// == The Almanac ==
// A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.
// Exits: south, up, east, west
// Here: carol.
// Earlier here:
// » carol brings the Almanac its errand for week 1. Streak: 1.
// carol solved The Almanac.
// > present rubbing
// That is the bell rubbing, week 1. The page wants one from this week, week 7.
// > i
// You carry: brass lens (lens, from The Forger's Stall), leaf of week 0, streak 99 (leaf, from The Copyist's Desk), bell rubbing, week 0 (rubbing, from The Copyist's Desk), leaf of week 1, streak 1 (leaf, from The Almanac).
// > read almanac
// The Almanac lies open at week 7. The page asks for a rubbing of the great bell, taken that week.
// The Belfry is up the stair from here: ring the bell and take a rubbing. A rubbing is good for the week it was taken.
// Next week's page asks for your star chart from the Observatory and a rubbing of the great bell, taken that week. This one turns in 172300 blocks (about 7 days).
// Your streak of 1 has lapsed; this page starts a new one.
// (present rubbing and leaf: the Almanac writes each new week into the leaf you carry)
// > read almanac
// The Almanac lies open at week 7. The page asks for a rubbing of the great bell, taken that week.
// The Belfry is up the stair from here: ring the bell and take a rubbing. A rubbing is good for the week it was taken.
// Next week's page asks for your star chart from the Observatory and a rubbing of the great bell, taken that week. This one turns in 172300 blocks (about 7 days).
// (present rubbing)
