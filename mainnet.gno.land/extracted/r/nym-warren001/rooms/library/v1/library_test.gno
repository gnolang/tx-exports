// The library played against the real world. The test is a package of its
// own (library_test), not the room's: a test function in the room's package
// runs as the room's realm, and could not act as the admin, who digs the
// Threshold's exits. The other quest rooms are imported so that their inits
// register them: the ladder leads to the observatory, the tinker makes the
// lens it asks for, and the forger's stall sells a look-alike lens minted
// by the wrong room.
package library_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/forger/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// owner owns the quest's rooms under gno test, which loads packages
	// without a signer (library.gno, owner).
	owner           = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"
	observatoryPath = "gno.land/r/nym-warren001/rooms/observatory/v1"
)

// {alice} and {bob} stand for their bearings (TestTranscript).
const transcript = `
# The admin dug the Threshold's exits (TestTranscript); the rooms' owner
# digs the ways back, and the ladder up.
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library west threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig tinker east threshold
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig forger north threshold

alice> @join alice
alice> e
  == The Lamplit Library ==
  Shelves climb the brick walls
  A riddle lies open on the lectern, waiting for an answer: read riddle, then answer <word>.
  A note is pinned to the bottom rung of the ladder.
  Exits: west, up
alice> help
  This room: read, answer, climb.
alice> read book
  Two books here are meant for readers
alice> read riddle
  Light every candle and you lose me
  What am I?" (answer <word>)
alice> x lectern
  What am I?

# Wrong answers: a nudge for a near miss, a hint for the rest.
alice> answer
  Answer what? Try: answer <words>.
alice> answer the moon
  The moon only borrows its light
alice> answer a candle
  A flame you could blow out.
alice> answer a ghost
  The candles burn on, unimpressed. Think of what the dark gives back.
# A guess typed on its own is an answer too, while the riddle is open.
alice> sun
  The sun is one of them
alice> answer: A star!
  a silver feather lies across the page.
  You receive the silver feather.
alice> look
  The riddle on the lectern is answered; its feather is yours.
alice> answer star
  You have already solved the riddle.
alice> answer moon
  You have already solved the riddle.
alice> read lectern
  You have already solved it.
alice> i
  You carry: silver feather (feather, from The Lamplit Library).
alice> x feather
  made by The Lamplit Library (gno.land/r/nym-warren001/rooms/library/v1). From the lectern's riddle book, light as breath.

# The atlas shows each reader a bearing of their own, the same every time.
alice> read atlas
  The star atlas falls open
  bearing {alice}.
  dial its bearing on the telescope upstairs.
alice> x star atlas
  bearing {alice}.

# The ladder: no lens, then a lens from the wrong room, then the tinker's.
alice> climb ladder
  A note on the bottom rung stops you: "The great telescope has no eyepiece.
alice> u
  Lenses are ground at the tinker's, across the Threshold.
alice> read note
  — the Astronomer
alice> w
alice> s
  == The Forger's Stall ==
alice> buy lens
  hands it over.
alice> n
alice> e
alice> u
  Your lens was not ground in the tinker's workshop
alice> look
  A note is pinned to the bottom rung of the ladder.
alice> w
alice> w
alice> pull lever
alice> assemble lens
  You receive the brass lens.
alice> e
alice> e
  You carry a lens from the tinker's: the ladder is yours to climb.
alice> use ladder
  == The Observatory ==
alice> d
  == The Lamplit Library ==

# bob finds his own bearing, hears what the room said when alice solved
# it, and solves it himself with another answer, typed on its own; alice,
# beside him, hears the candles gutter for him in turn.
bob> @join bob
bob> e
  == The Lamplit Library ==
  a ginger cat sleeps in their warmth.
  Here: alice.
  Earlier here:
  » alice answers the riddle. The candles gutter, a silver feather settles on the page, and alice takes it.
  alice solved The Lamplit Library.
bob> read atlas
  bearing {bob}.
bob> starlight
  You receive the silver feather.
alice> x cat
  » bob answers the riddle. The candles gutter, a silver feather settles on the page, and bob takes it.
  bob solved The Lamplit Library.
  A ginger cat sleeps curled by the candles
  whenever someone answers wrong.
alice> pet the cat
  The cat purrs without waking
bob> star
  You have already solved the riddle.
bob> x shelves
  ninety-volume history of weather
bob> x statue
  stone rabbit
bob> x desk
  You see nothing special.
bob> read
  Read what?
bob> dance
  "dance" is not a command here. Type help to see what you can do.
bob> u
  A note on the bottom rung stops you
`

func TestTranscript(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	for _, d := range []struct{ dir, to string }{{"east", "library"}, {"west", "tinker"}, {"south", "forger"}} {
		world.Dig(cross(cur), "threshold", d.dir, d.to, "")
	}
	alice := templates.Code(observatoryPath, kittest.Addr("alice"), 4)
	bob := templates.Code(observatoryPath, kittest.Addr("bob"), 4)
	if alice == bob {
		t.Fatalf("alice and bob share a bearing, %s", alice)
	}
	script := strings.NewReplacer("{alice}", alice, "{bob}", bob).Replace(transcript)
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

// After the transcript both players are among the library's first solvers,
// and the room belongs to the account that deployed it.
func TestSolvers(t *testing.T) {
	room := world.RoomJSON("library")
	for _, want := range []string{`"title":"The Lamplit Library"`, `"firstSolvers":["alice","bob"]`, `"owner":"` + string(kittest.Addr(owner)) + `"`} {
		if !strings.Contains(room, want) {
			t.Errorf("RoomJSON(library) lacks %s:\n%s", want, room)
		}
	}
}
