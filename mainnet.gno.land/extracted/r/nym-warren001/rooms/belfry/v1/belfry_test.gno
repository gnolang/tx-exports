// The Belfry played against the real world over two weeks. The test is a
// package of its own (belfry_test), so that it can act as the admin, who
// digs the Threshold's exits. The Almanac's test plays the Belfry together
// with the Almanac.
package belfry_test

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/copyist/v1"
	belfry "gno.land/r/nym-warren001/rooms/belfry/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// One rubbing a week for each player; a ring that gives none still rings
// for the others in the tower.
const week0 = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig belfry down threshold
alice> @join alice
alice> u
  == The Belfry ==
  An owl sleeps in the rafters.
  Exits: down
alice> help
  This room: ring, read.
bob> @join bob
bob> u
alice> ring bell
  You haul on the rope. High above, the great bell booms, and the tower hums with it.
  While it hums you press paper to its rim and take a rubbing.
  You receive the bell rubbing, week 0.
bob> look
  » alice hauls on the rope, and the great bell booms overhead.
alice> x rubbing
  bell rubbing, week 0 — rubbing #
  Taken from the Belfry's great bell in week 0. The Almanac asks for these.
alice> ring
  You took this week's rubbing already. The rim takes a new one when the week turns, in
bob> look
  » alice hauls on the rope, and the great bell booms overhead.
bob> pull rope
  You receive the bell rubbing, week 0.
alice> x bell
  Its rim is worn bright where hands have taken rubbings.
alice> read tally
  this is week 0, and the next begins in
alice> x owl
  It has heard them all before.
alice> x table
  for taking rubbings of the bell's rim
alice> x ceiling
  You see nothing special.
alice> ring the doorbell
  You can't ring that here.
alice> dance
  "dance" is not a command here.
`

// The week turns: last week's rubbing comes back to the rim, and the wax
// takes the new week over it, so each player carries one rubbing.
const week1 = `
alice> ring bell
  You still carry a rubbing from an earlier week. Hold it to the rim (ring bell with rubbing)
alice> i
  You carry: bell rubbing, week 0 (rubbing, from The Belfry).
alice> ring bell with rubbing
  While it hums you press your bell rubbing, week 0 to its rim, and the wax takes the bell again.
  You receive the bell rubbing, week 1.
alice> ring bell with rubbing
  You took this week's rubbing already.
alice> i
  You carry: bell rubbing, week 1 (rubbing, from The Belfry).
bob> drop rubbing
bob> ring bell
  While it hums you press paper to its rim and take a rubbing.
  You receive the bell rubbing, week 1.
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
	world.Dig(cross(cur), "threshold", "up", "belfry", "")
	play(cur, t, week0)
	testing.SkipHeights(belfry.WeekBlocks - runtime.ChainHeight()%belfry.WeekBlocks)
	play(cur, t, week1)
	// One flag, the week of the last rubbing, is all the room remembers
	// for a player, and the world keeps it. (PlayerJSON lists it since
	// after the release Onyx runs, 3b45dfc; there the check is skipped.)
	if p := world.PlayerJSON("alice"); strings.Contains(p, `"progress":`) &&
		!strings.Contains(p, `"room":"gno.land/r/nym-warren001/rooms/belfry/v1","visits":1,"solved":false,"flags":["wk=1"]`) {
		t.Errorf("alice's record in the Belfry: %s", p)
	}
}

// A player whose hands are full gets no rubbing, and the week stays open:
// a rubbing given then would fall to the floor, where anyone may take it.
// The copyist's desk, east of the tower here, sells the trinkets that fill
// frank's hands. (After TestTranscript, which digs the tower in.)
func TestFullHands(cur realm, t *testing.T) {
	script := "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig belfry east copyist west\nfrank> @join frank\nfrank> u\nfrank> e\n"
	for i := 0; i < 24; i++ {
		script += "frank> buy trinket\n"
	}
	play(cur, t, script+"frank> w\n")
	look := func() string {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr("frank")))
		return world.Do(cross(cur), "look")
	}
	before := look()
	play(cur, t, `frank> ring bell
  Your hands are full, and a rubbing would fall to the floor. Free a hand and ring again: this week's rubbing waits for you.
`)
	if after := look(); after != before {
		t.Errorf("the floor changed: %s\nwas: %s", after, before)
	}
	play(cur, t, `frank> drop trinket
frank> ring bell
  While it hums you press paper to its rim and take a rubbing.
  You receive the bell rubbing, week
frank> ring bell
  You took this week's rubbing already.
`)
}
