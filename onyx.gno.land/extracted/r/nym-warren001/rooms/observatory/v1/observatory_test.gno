// The whole Star Chart quest played against the real world as the launch
// lays it out, from the commons, where newcomers arrive, across the three
// rooms of three builders and home again: alice goes straight through, bob
// gets stuck three ways and recovers from each, and each hears what the
// rooms tell the other. The test is a package of its own
// (observatory_test), not the room's: a test function in the room's package
// runs as the room's realm, and could not act as the admin, who digs the
// Threshold's exits and sets the spawn. The forger's stall sells
// look-alikes minted by the wrong room.
package observatory_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/forger/v1"
	_ "gno.land/r/nym-warren001/rooms/commons/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// path is the observatory's, whose lock codes the atlas reveals.
const path = "gno.land/r/nym-warren001/rooms/observatory/v1"

// {alice} and {bob} stand for their bearings (TestQuest).
const quest = `
# The admin dug the Threshold's exits and made the commons the spawn
# (TestQuest); the rooms' owner digs the ways back, and the ladder from the
# library to the observatory.
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig commons south threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library west threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig tinker east threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig forger north threshold

# alice, straight through from where she arrives: riddle, bearing, wheel,
# lens, telescope.
alice> @join alice
  == The Commons ==
  the Star Chart quest included
alice> s
  == The Threshold ==
alice> e
  == The Lamplit Library ==
  A note is pinned to the bottom rung of the ladder.
  Exits: west, up
alice> u
  Lenses are ground at the tinker's, across the Threshold.
alice> read riddle
  What am I?
alice> answer star
  You receive the silver feather.
alice> read atlas
  bearing {alice}.
alice> w
alice> w
  == The Tinker's Workshop ==
  The grinding wheel by the anvil is still
alice> read plans
  Polish with a silver feather from the library
alice> pull lever
  the grinding wheel catches the great gears' drive
alice> assemble lens
  You receive the brass lens.
alice> e
alice> e
alice> climb ladder
  == The Observatory ==
  there is nothing overhead but stars.
  an owl keeps watch from the parapet.
  The telescope waits for your lens and your star's bearing. (dial <bearing> on telescope)
  Exits: down
alice> help
  This room: dial, turn, read.
alice> read
  Dial its bearing here (dial 1234 on telescope)
alice> use lens
  You fit your brass lens to the eyepiece.
alice> x star-stone
  A star-stone, dark as a cold coal.
alice> dial 12 on telescope
  The telescope takes a 4-digit code.
alice> dial {bob} on telescope
  That is not your star: every reader's bearing is different, and the atlas in the library has yours.
alice> dial {alice} on telescope
  In the eyepiece one star burns steady and close
  You receive the star chart.
  The Astronomer's logbook takes your name
  the star-stone wakes and begins to glow.
  The Star Chart is yours, and the quest is done.
alice> x chart
  star chart — chart #
  Bearing {alice}, charted by alice at block
alice> dial {alice}
  Your star is charted already, and the chart is yours.
alice> look
  The telescope still points at your star.
alice> look through telescope
  Your star burns steady in the eyepiece
alice> x moss
  soft and silent underfoot.
alice> x owl
  as if you were a comet that had come too close.
alice> i
  You carry: silver feather (feather, from The Lamplit Library), brass lens (lens, from The Tinker's Workshop), star chart (chart, from The Observatory).

# bob is stuck at the ladder without a lens, and buys one from a stranger.
bob> @join bob
  == The Commons ==
bob> s
bob> e
  Earlier here:
  » alice answers the riddle.
  alice solved The Lamplit Library.
bob> climb
  A note on the bottom rung stops you
bob> w
bob> s
bob> buy lens
  hands it over.
bob> n
bob> e
bob> climb
  Your lens was not ground in the tinker's workshop
# Stuck again: a forged feather at the tinker's.
bob> w
bob> s
bob> buy feather
bob> n
bob> w
  The lever is down, and the grinding wheel by the anvil spins
  Earlier here:
  » alice hauls the lever down.
  » alice grinds a lens at the humming wheel
  alice solved The Tinker's Workshop.
bob> assemble lens
  it is not one of the library's.
# He earns the library's feather, then stops the wheel by mistake: making
# the lens puts it back in gear.
bob> e
bob> e
bob> answer stars
  You receive the silver feather.
bob> w
bob> w
bob> raise lever
  The grinding wheel slips out of gear, slows, and stops.
bob> assemble lens
  The wheel is still, so you haul the lever down first.
  You receive the brass lens.
bob> e
bob> e
bob> u
  == The Observatory ==
  The telescope waits for your lens
  Here: alice.
  Earlier here:
  » alice dials a bearing. The telescope swings, slow as a sleeper, and settles on a star of their own.
  » On its stand, the star-stone wakes and begins to glow.
  alice solved The Observatory.
# Stuck the third way: alice's bearing is not bob's.
alice> 'mine was {alice}
bob> dial {alice} on telescope
  alice says: mine was {alice}
  That is not your star
bob> d
bob> read atlas
  bearing {bob}.
bob> u
bob> turn dial to {bob}
  You receive the star chart.
  The Astronomer's logbook takes your name
  The Star Chart is yours, and the quest is done.
  home takes you there
bob> x crystal
  The star-stone glows softly.
# alice, beside him, hears his star found; the stone was woken once.
alice> i
  » bob dials a bearing. The telescope swings
  bob solved The Observatory.
  You carry:

# Home, to the commons, where the Warden knows a star chart when he sees one.
alice> home
  == The Commons ==
alice> talk to warden
  The Warden spots the star chart under your arm and grins.
  how about a room of your own?
`

func TestQuest(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	for _, d := range []struct{ dir, to string }{{"north", "commons"}, {"east", "library"}, {"west", "tinker"}, {"south", "forger"}} {
		world.Dig(cross(cur), "threshold", d.dir, d.to, "")
	}
	world.SetSpawn(cross(cur), "commons") // as the launch does, before handing governance on
	alice := templates.Code(path, kittest.Addr("alice"), 4)
	bob := templates.Code(path, kittest.Addr("bob"), 4)
	if alice == bob {
		t.Fatalf("alice and bob share a bearing, %s", alice)
	}
	script := strings.NewReplacer("{alice}", alice, "{bob}", bob).Replace(quest)
	for _, s := range kittest.Parse(script) {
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

// After the quest, both players are the observatory's first solvers, in
// the order they found their stars, and the first chart woke the
// star-stone for everyone.
func TestAfterQuest(t *testing.T) {
	room := world.RoomJSON("observatory")
	for _, want := range []string{`"firstSolvers":["alice","bob"]`, `"solves":2`, `"state":"crystal=glow"`} {
		if !strings.Contains(room, want) {
			t.Errorf("RoomJSON(observatory) lacks %s:\n%s", want, room)
		}
	}
	for _, who := range []string{"alice", "bob"} {
		if p := world.PlayerJSON(who); !strings.Contains(p, `"solves":3`) {
			t.Errorf("%s has not solved all three rooms:\n%s", who, p)
		}
	}
}
