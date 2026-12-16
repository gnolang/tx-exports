// The east wing played against the real world as the launch would lay it
// out: dug from the Portal Hall by the hall's owner, who owns the wings
// too, and opened to builders. dana and erin are builders who own one
// room each (fixtures/nook, fixtures/attic). The test is a package of its
// own (eastwing_test), so that it can act as the admin, who digs the
// Threshold's exits. The hall is fixtures/hall, a stand-in with the Portal
// Hall's title and owner: importing rooms/portalhall here would deploy it
// before its own tests do. The hall's portal echoes are its own tests' to play.
package eastwing_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/attic/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1"
	_ "gno.land/r/nym-warren001/fixtures/hall/v1"
	_ "gno.land/r/nym-warren001/fixtures/nook/v1"
	_ "gno.land/r/nym-warren001/fixtures/study/v1"
	_ "gno.land/r/nym-warren001/rooms/commons/v1"
	_ "gno.land/r/nym-warren001/rooms/eastwing/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	_ "gno.land/r/nym-warren001/rooms/westwing/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// owner owns the hall and both wings under gno test (the rooms' testOwner),
// and the bare and study fixtures.
const owner = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"

// The hall's owner digs both wings in, with their ways back. Until the
// wing is opened, it is its owner's alone.
const closed = `
` + owner + `> @dig hall north threshold
` + owner + `> @dig library up observatory down
` + owner + `> @dig hall east eastwing west
` + owner + `> @dig hall west westwing east
dana> @dig eastwing nook nook out
  !you can only dig from a room you own, or from an open room to a room you own
`

const open = `
alice> @join alice
alice> s
  == The Portal Hall ==
  Exits: north, east, west
bob> @join bob
bob> s
alice> e
  == The Portal Hall, East Wing ==
  open to the stars like the hall itself
  Exits: west
bob> look
alice> help
  This room: read, enter, touch.
alice> read signpost
  The signpost's arms all point at the arches.
  OPEN A PORTAL HERE. This is the Portal Hall's east wing.
  one here, one in the west wing and one in the hall itself.
  call Dig on gno.land/r/nym-warren001/world/v1 with four words: this wing's path,
  Dig("gno.land/r/nym-warren001/rooms/eastwing/v1", "cellar", "gno.land/r/you/cellar/v1", "out")
  Undig("gno.land/r/nym-warren001/rooms/eastwing/v1", "cellar")
  on the signpost in the hall, west of here.
  Below, in chalk: no portal is open in this wing yet. Be the first.

# A builder digs a portal into a room of their own, with the way back.
dana> @dig eastwing nook nook out
alice> look
  Exits: west, nook
alice> read
  Below, in chalk: one portal is open in this wing. @exits shows where it leads.
alice> @exits
  west → The Portal Hall (hall)
  nook → Dana's Nook (nook)

# Every way of naming a portal goes through it.
alice> nook
  == Dana's Nook ==
  Exits: out
alice> out
  == The Portal Hall, East Wing ==
alice> enter nook
  == Dana's Nook ==
alice> out
alice> enter the nook portal
  == Dana's Nook ==
alice> out
alice> step through nook
  == Dana's Nook ==
alice> out
alice> go nook
  == Dana's Nook ==
alice> out
# And "hall" is the way back.
alice> hall
  == The Portal Hall ==
alice> e
alice> enter hall
  == The Portal Hall ==
alice> e

# One portal per builder in each room: a second here is refused, but the
# hall and the other wing each give dana one more.
dana> @dig eastwing nook2 nook
  !you already have an exit from eastwing; an open room gives each builder one
dana> @dig hall nook nook
dana> @dig westwing nook nook
# As the signpost says, by the wing's path.
erin> @dig gno.land/r/nym-warren001/rooms/eastwing/v1 attic attic out
alice> read signpost
  Below, in chalk: two portals are open in this wing.
alice> attic
  == Erin's Attic ==
alice> out
# Only into a room of your own: mallory owns none.
mallory> @dig eastwing study study
  !you can only dig from a room you own, or from an open room to a room you own

# What the wing does not know is the world's to answer.
alice> enter the portal
  Open portals are exits: type @exits to see where each one leads
alice> touch arch
  cool as glass
alice> x crystals
  brightest by the ones that hum
alice> x statue
  A stone rabbit
alice> x signpost
  OPEN A PORTAL HERE.
alice> enter garden
  You can't enter that here.
alice> garden
  "garden" is not a command here.
alice> go garden
  You can't go that way.
alice> read book
  You can't read that here.
alice> touch
  Touch what?
alice> w
  == The Portal Hall ==
  Exits: north, east, west, nook
`

func play(cur realm, t *testing.T, script string) {
	t.Helper()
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

// try runs f as who and returns what it panicked with, or "ok".
func try(cur realm, who string, f func()) string {
	testing.SetRealm(testing.NewUserRealm(kittest.Addr(who)))
	switch v := revive(f).(type) {
	case nil:
		return "ok"
	case string:
		return v
	}
	return "panic"
}

func TestTranscript(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	// The launch layout (tools/launch.sh), so that the wings land where they
	// will on the chain.
	for _, d := range []struct{ dir, to string }{{"north", "commons"}, {"east", "library"}, {"west", "tinker"}, {"south", "hall"}} {
		world.Dig(cross(cur), "threshold", d.dir, d.to, "")
	}
	play(cur, t, closed)
	// The wings land beside the hall, in cells the launch layout leaves free.
	for _, c := range []struct{ slug, at string }{
		{"commons", `"x":0,"y":-1,"placed":true`}, {"library", `"x":1,"y":0,"placed":true`}, {"tinker", `"x":-1,"y":0,"placed":true`},
		{"observatory", `"x":1,"y":-1,"placed":true`}, {"hall", `"x":0,"y":1,"placed":true`},
		{"eastwing", `"x":1,"y":1,"placed":true`}, {"westwing", `"x":-1,"y":1,"placed":true`},
	} {
		if j := world.RoomJSON(c.slug); !strings.Contains(j, c.at) {
			t.Errorf("%s is not at %s: %s", c.slug, c.at, j)
		}
	}
	// The launch opens the hall and each wing once they are dug in (kittest
	// has no directive for SetOpen, which only a room's owner may call).
	for _, r := range []string{"hall", "eastwing", "westwing"} {
		if got := try(cur, owner, func() { world.SetOpen(cross(cur), r, true) }); got != "ok" {
			t.Fatalf("SetOpen(%s): %s", r, got)
		}
	}
	play(cur, t, open)
}

// A builder may close only their own portal; the wing's owner may close
// any. Twelve exits fill the wing, the way back among them.
func TestFull(cur realm, t *testing.T) {
	for _, c := range []struct{ who, dir, want string }{
		{"erin", "nook", "you can only undig from a room you own, or an exit of an open room that leads to a room you own"},
		{"dana", "nook", "ok"},
		{owner, "attic", "ok"},
	} {
		if got := try(cur, c.who, func() { world.Undig(cross(cur), "eastwing", c.dir) }); !strings.Contains(got, c.want) {
			t.Errorf("%s undigs %s: %s, want %s", c.who, c.dir, got, c.want)
		}
	}
	// The owner is not limited to one exit: eleven to any listed room,
	// with the way back, make twelve.
	for i, to := range []string{"bare", "study", "bare", "study", "bare", "study", "bare", "study", "bare", "study", "bare"} {
		dir := "p" + string(rune('a'+i))
		if got := try(cur, owner, func() { world.Dig(cross(cur), "eastwing", dir, to, "") }); got != "ok" {
			t.Fatalf("the owner digs %s: %s", dir, got)
		}
	}
	if got := try(cur, "dana", func() { world.Dig(cross(cur), "eastwing", "nook", "nook", "") }); got != "warren: eastwing already has 12 exits" {
		t.Errorf("a thirteenth exit: %s", got)
	}
	r := world.RoomJSON("eastwing")
	for _, want := range []string{`"owner":"` + owner + `"`, `"open":true`, `"listed":true`, `"handler":true`, `"describe":false`} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON lacks %s: %s", want, r)
		}
	}
	// No portal hums here: the wing's log holds no echo.
	if strings.Contains(r, `"kind":"echo"`) {
		t.Errorf("the wing's log has an echo: %s", r)
	}
}
