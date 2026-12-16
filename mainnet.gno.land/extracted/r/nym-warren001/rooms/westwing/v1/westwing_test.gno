// The west wing played against the real world, dug from the Portal Hall
// by the hall's owner, who owns the wings too. dana and erin are builders
// who own one room each (fixtures/nook, fixtures/attic). The east wing's
// test plays the rules of digging in full; this one plays the west wing's
// own words. The test is a package of its own (westwing_test), so that it
// can act as the admin, who digs the Threshold's exits. The hall is
// fixtures/hall, a stand-in with the Portal Hall's title and owner (see the
// east wing's test).
package westwing_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/attic/v1"
	_ "gno.land/r/nym-warren001/fixtures/hall/v1"
	_ "gno.land/r/nym-warren001/fixtures/nook/v1"
	_ "gno.land/r/nym-warren001/rooms/westwing/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// owner owns the hall and the wing under gno test (the rooms' testOwner).
const owner = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"

const closed = `
` + owner + `> @dig hall north threshold
` + owner + `> @dig hall west westwing east
erin> @dig westwing attic attic out
  !you can only dig from a room you own, or from an open room to a room you own
`

const open = `
alice> @join alice
alice> s
alice> w
  == The Portal Hall, West Wing ==
  walled in clipped hedge and floored with moss
  Exits: east
alice> help
  This room: read, enter, touch.
alice> read signpost
  OPEN A PORTAL HERE. This is the Portal Hall's west wing.
  one here, one in the east wing and one in the hall itself.
  call Dig on gno.land/r/nym-warren001/world/v1 with four words: this wing's path,
  Dig("gno.land/r/nym-warren001/rooms/westwing/v1", "cellar", "gno.land/r/you/cellar/v1", "out")
  Undig("gno.land/r/nym-warren001/rooms/westwing/v1", "cellar")
  on the signpost in the hall, east of here.
  Below, in chalk: no portal is open in this wing yet. Be the first.
erin> @dig westwing attic attic out
dana> @dig westwing nook nook
alice> read
  Below, in chalk: two portals are open in this wing.
alice> attic
  == Erin's Attic ==
alice> out
  == The Portal Hall, West Wing ==
alice> enter nook
  == Dana's Nook ==
alice> home
alice> s
alice> w
alice> step through the attic portal
  == Erin's Attic ==
alice> out
alice> x well
  Coins glint at the bottom
alice> touch ferns
  a frog that watches the arches
alice> x frog
  a frog that watches the arches
alice> touch portal
  cool as glass
alice> hall
  == The Portal Hall ==
alice> w
alice> enter hall
  == The Portal Hall ==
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

func TestTranscript(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	world.Dig(cross(cur), "threshold", "south", "hall", "")
	play(cur, t, closed)
	for _, r := range []string{"hall", "westwing"} {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(owner)))
		world.SetOpen(cross(cur), r, true)
	}
	play(cur, t, open)
	r := world.RoomJSON("westwing")
	for _, want := range []string{`"owner":"` + owner + `"`, `"open":true`, `"listed":true`, `"handler":true`, `"describe":false`,
		`"exits":[{"dir":"east","to":"gno.land/r/nym-warren001/fixtures/hall/v1","slug":"hall"},` +
			`{"dir":"attic","to":"gno.land/r/nym-warren001/fixtures/attic/v1","slug":"attic"},` +
			`{"dir":"nook","to":"gno.land/r/nym-warren001/fixtures/nook/v1","slug":"nook"}]`} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON lacks %s: %s", want, r)
		}
	}
}
