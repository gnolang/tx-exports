// The tinker's workshop played against the real world, by two players who
// share its grinding wheel. The test is a package of its own (tinker_test), not the
// room's: a test function in the room's package runs as the room's realm,
// and could not act as the admin, who digs the Threshold's exits. The
// library is imported for its feathers, the forger's stall for a feather
// minted by the wrong room.
package tinker_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/forger/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const transcript = `
# The admin dug the Threshold's exits (TestTranscript); the rooms' owner
# digs the ways back.
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig tinker east threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library west threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig forger north threshold

alice> @join alice
alice> w
  == The Tinker's Workshop ==
  two great gears turn overhead
  The grinding wheel by the anvil is still, and the lever beside it is up.
  Exits: east
alice> help
  This room: pull, assemble, read.
alice> read plans
  LENSES. Lever down, so the wheel takes the drive.
  Polish with a silver feather from the library
alice> x anvil
  A lens blank of clear glass
alice> x lever
  Down, the wheel takes the great gears' drive

# Every step of the recipe has its own refusal.
alice> assemble lens
  the wheel is still. The lever beside it puts it in gear.
alice> turn wheel
  far too heavy to turn by hand
alice> x gears
  the grinding wheel by the anvil is still.
alice> pull
  Pull what?
alice> pull chain
  You can't pull that here.
alice> pull lever
  the grinding wheel catches the great gears' drive and begins to spin.
alice> x wheel
  the grinding wheel by the anvil spins with them.
alice> make lens
  It wants polishing with something finer than any cloth: the plans say a silver feather, from the library.

# The wheel is the room's: bob walks in, finds it turning, and hears who
# set it going.
bob> @join bob
bob> w
  The lever is down, and the grinding wheel by the anvil spins with the great gears.
  Here: alice.
  Earlier here:
  » alice hauls the lever down. With a clank the grinding wheel catches the drive and begins to spin.
# A silver feather from any room but the library is refused, and the
# refusal says why.
bob> e
bob> s
bob> buy feather
  hands you a silver feather.
bob> n
bob> w
bob> assemble lens
  Your feather leaves scratches on it: it is not one of the library's.

# alice fetches the library's feather and makes her lens.
alice> e
alice> e
alice> answer star
  You receive the silver feather.
alice> w
alice> w
alice> use feather on the wheel
  polish it with the silver feather until it holds the lantern light like water.
  The feather is none the worse.
  You receive the brass lens.
alice> i
  You carry: silver feather (feather, from The Lamplit Library), brass lens (lens, from The Tinker's Workshop).
alice> x lens
  made by The Tinker's Workshop (gno.land/r/nym-warren001/rooms/tinker/v1). Ground at the tinker's, ringed in brass.
alice> assemble lens
  You already carry a brass lens from this bench.

# bob, at the bench beside her, heard alice make her lens. Anyone can stop
# the wheel, for everyone, and everyone here hears it stop.
bob> pull lever
  » alice grinds a lens at the humming wheel, polishes it with a silver feather and rings it in brass.
  alice solved The Tinker's Workshop.
  You heave the lever up. The grinding wheel slips out of gear, slows, and stops.
alice> look
  » bob heaves the lever up. The grinding wheel slips out of gear, slows, and stops.
  The grinding wheel by the anvil is still
bob> assemble lens
  the wheel is still.

# A lens passed on leaves its maker free to make another, and a maker
# with a feather puts a stopped wheel back in gear herself.
alice> give lens to bob
  You give the brass lens to bob.
bob> make lens
  alice gives the brass lens to bob.
  You already carry a brass lens from this bench.
alice> assemble lens
  The wheel is still, so you haul the lever down first.
  You receive the brass lens.
alice> x wheel
  spins with them.

# Down and up mean what they say, whatever the lever's state: two players
# following the plans never undo each other. A lever that does not move
# makes no sound.
alice> pull lever down
  The lever is already down
bob> lower lever
  » alice hauls the lever down, and the grinding wheel catches the drive.
  » alice grinds a lens at the humming wheel
  The lever is already down
bob> raise lever
  You heave the lever up.
alice> pull lever up
  » bob heaves the lever up.
  The lever is already up
alice> use lever
  You haul the lever down.
bob> look
  » alice hauls the lever down.
  The lever is down

# The rest of the workshop.
bob> x clock
  wound with the brass key
bob> x key
  far too heavy to carry off.
bob> x glass bench
  every lens made here leaves with its maker.
bob> x stool
  as if someone had just stood up.
bob> x sawdust
  never quite away.
alice> dance
  "dance" is not a command here. Type help to see what you can do.
`

func TestTranscript(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	for _, d := range []struct{ dir, to string }{{"west", "tinker"}, {"east", "library"}, {"south", "forger"}} {
		world.Dig(cross(cur), "threshold", d.dir, d.to, "")
	}
	for _, s := range kittest.Parse(transcript) {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(s.Actor)))
		out := ""
		abort := revive(func() {
			switch s.Kind {
			case "join":
				out = world.Join(cross(cur), s.Command)
			case "dig":
				f := append(strings.Fields(s.Command), "") // f[3] is back, or ""
				world.Dig(cross(cur), f[0], f[1], f[2], f[3])
			default:
				out = world.Do(cross(cur), s.Command)
			}
		})
		if diff := s.Check(out, abort); diff != "" {
			t.Fatal(diff)
		}
	}
}

// The wheel is scene state, kept by the world for the room and drawn in its
// picture: after the transcript the lever is down and the wheel turns, in
// the room's record and in the SVG that ghosts see.
func TestSceneState(t *testing.T) {
	room := world.RoomJSON("tinker")
	if !strings.Contains(room, `"state":"lever=down;wheel=turning"`) {
		t.Errorf("RoomJSON(tinker) state:\n%s", room)
	}
	if !strings.Contains(room, `"firstSolvers":["alice"]`) {
		t.Errorf("RoomJSON(tinker) solvers:\n%s", room)
	}
	// The wheel spins with the two great gears, which always do.
	if svg := world.SceneSVG("tinker"); strings.Count(svg, `<use href="#gear.turning"`) != 3 || !strings.Contains(svg, `<use href="#lever.down"`) {
		t.Errorf("SceneSVG(tinker) does not draw the lever down and three turning gears:\n%s", svg)
	}
}
