// The Almanac played against the real world over nine weeks, laid out as
// the launch would place it: west of the Commons, with the Belfry up its
// stair. The test is a package of its own (almanac_test), not the room's:
// a test function in the room's package runs as the room's realm, and
// could not act as the admin, who digs the Threshold's exits. The launch
// rooms are imported so that their inits register them; the forger's
// stall and the copyist's desk sell look-alikes minted by the wrong rooms.
package almanac_test

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/copyist/v1"
	_ "gno.land/r/nym-warren001/fixtures/forger/v1"
	almanac "gno.land/r/nym-warren001/rooms/almanac/v1"
	belfry "gno.land/r/nym-warren001/rooms/belfry/v1"
	_ "gno.land/r/nym-warren001/rooms/commons/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// The rooms' owner under gno test (almanac.gno, owner), who digs the ways
// between them.
const owner = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"

// Week 0 asks for a lens. alice has none, earns the library's feather,
// grinds one, and brings it; bob, standing by, hears it. carol brings the
// forger's look-alike and is refused by name.
const week0 = `
` + owner + `> @dig commons south threshold
` + owner + `> @dig tinker east threshold
` + owner + `> @dig library west threshold
` + owner + `> @dig library up observatory down
` + owner + `> @dig commons west almanac east
` + owner + `> @dig almanac up belfry down
` + owner + `> @dig almanac south copyist north
` + owner + `> @dig tinker south forger north
bob> @join bob
bob> n
bob> w
  == The Almanac ==
  Read the almanac to see the page.
  Exits: east, up, south
bob> help
  This room: read, present.
alice> @join alice
alice> n
  == The Commons ==
alice> w
  == The Almanac ==
alice> read almanac
  The Almanac lies open at week 0. The page asks for a brass lens from the Tinker's Workshop.
  The tinker's bench is west of the Threshold
  Next week's page asks for a rubbing of the great bell, taken that week. This one turns in
  (present lens)
alice> present lens
  The page for week 0 asks for a brass lens from the Tinker's Workshop.
  Still missing: a brass lens from the Tinker's Workshop.
alice> x clock
  counts blocks, not hours. The page turns in
alice> e
alice> s
alice> e
  == The Lamplit Library ==
alice> answer star
  You receive the silver feather.
alice> w
alice> w
  == The Tinker's Workshop ==
alice> assemble lens
  You receive the brass lens.
alice> e
alice> n
alice> w
alice> present
  Name what you bring: present lens.
alice> present lens
  The Almanac takes the brass lens, and writes your name on the page for week 0.
  Your first week on the page.
  A leaf comes loose in your hand: leaf of week 0, streak 1.
bob> look
  » alice brings the Almanac its errand for week 0. Streak: 1.
  alice solved The Almanac.
alice> i
  You carry: silver feather (feather, from The Lamplit Library), leaf of week 0, streak 1 (leaf, from The Almanac).
alice> x leaf
  From the Almanac: alice brought the errand for week 0.
alice> present lens
  Your name is on this week's page already. The page turns in
alice> read
  Your name is on this week's page already. Streak: 1.
carol> @join carol
carol> w
carol> s
  == The Forger's Stall ==
carol> buy lens
carol> n
carol> e
carol> n
carol> w
carol> present lens
  That brass lens was made by gno.land/r/nym-warren001/fixtures/forger/v1. The page wants one from gno.land/r/nym-warren001/rooms/tinker/v1.
carol> i
  You carry: brass lens (lens, from The Forger's Stall).
`

// Week 1 asks for a rubbing of that week. alice rings the bell once (the
// second ring gives nothing) and, asked for it, brings last week's leaf,
// which the Almanac binds into the new one.
// carol's copied rubbing and copied leaf are refused; her own rubbing is
// taken, and the copied leaf stays hers.
const week1 = `
alice> read almanac
  The Almanac lies open at week 1. The page asks for a rubbing of the great bell, taken that week.
  Your streak: 1. Miss a week and the Almanac forgives it, once.
  (present rubbing and leaf: the Almanac writes each new week into the leaf you carry)
alice> present rubbing
  Still missing: a rubbing of the great bell, taken that week. The Belfry is up the stair from here
alice> u
  == The Belfry ==
alice> ring bell
  the great bell booms
  You receive the bell rubbing, week 1.
alice> ring bell
  You took this week's rubbing already.
alice> d
alice> present rubbing
  Bring your leaf too: present rubbing and leaf. The Almanac writes each new week into the leaf you carry.
alice> i
  bell rubbing, week 1 (rubbing, from The Belfry)
alice> present rubbing and leaf
  The Almanac takes the bell rubbing, week 1, and writes your name on the page for week 1.
  Streak: 2 weeks.
  It binds your leaf of week 0, streak 1 into the new one.
  A leaf comes loose in your hand: leaf of week 1, streak 2.
alice> i
  You carry: silver feather (feather, from The Lamplit Library), leaf of week 1, streak 2 (leaf, from The Almanac).
carol> s
  == The Copyist's Desk ==
carol> buy rubbing
carol> buy leaf
carol> n
carol> present rubbing
  That bell rubbing, week 1 was made by gno.land/r/nym-warren001/fixtures/copyist/v1. The page wants one from gno.land/r/nym-warren001/rooms/belfry/v1.
carol> u
carol> ring
  You receive the bell rubbing, week 1.
carol> d
carol> present rubbing and leaf
  The Almanac takes the bell rubbing, week 1, and writes your name on the page for week 1.
  Your first week on the page.
  A leaf comes loose in your hand: leaf of week 1, streak 1.
carol> i
  bell rubbing, week 1 (rubbing, from The Copyist's Desk), leaf of week 1, streak 99 (leaf, from The Copyist's Desk), leaf of week 1, streak 1 (leaf, from The Almanac)
`

// Week 2 asks to see a star chart and take a rubbing. alice misses it.
// bob has no chart, and the copyist's chart does not count.
const week2 = `
bob> read
  The Almanac lies open at week 2. The page asks for your star chart from the Observatory and a rubbing of the great bell, taken that week.
bob> u
bob> ring bell
  You receive the bell rubbing, week 2.
bob> d
bob> present rubbing
  Still missing: your star chart from the Observatory.
bob> s
bob> buy chart
bob> n
bob> present rubbing
  Still missing: your star chart from the Observatory.
`

// Week 3 asks for a lens and a rubbing. alice missed week 2, the page
// tells her so, and the Almanac forgives it: her streak goes on, its grace
// used. The tinker grinds her a second lens, because the Almanac took the
// first.
const week3 = `
alice> read almanac
  The page asks for a brass lens from the Tinker's Workshop and a rubbing of the great bell, taken that week.
  Your streak: 2. You missed last week's page; bring this one and the Almanac forgives that week, once.
  (present lens and rubbing and leaf: the Almanac writes each new week into the leaf you carry)
alice> u
alice> ring bell
  You receive the bell rubbing, week 3.
alice> d
alice> present rubbing
  Still missing: a brass lens from the Tinker's Workshop.
alice> e
alice> s
alice> w
alice> assemble lens
  You receive the brass lens.
alice> e
alice> n
alice> w
alice> present rubbing
  Name what you bring: present lens and rubbing and leaf.
alice> present lens and rubbing and leaf
  The Almanac takes the brass lens and the bell rubbing, week 3, and writes your name on the page for week 3.
  Streak: 3. The Almanac forgives the week you missed; miss another and the streak starts again.
  It binds your leaf of week 1, streak 2 into the new one.
  A leaf comes loose in your hand: leaf of week 3, streak 3.
alice> read
  Your name is on this week's page already. Streak: 3.
`

// Week 4 looks at the library's feather and takes a rubbing.
const week4 = `
alice> read almanac
  The page asks for your silver feather from the Lamplit Library and a rubbing of the great bell, taken that week.
  Your streak: 3. The Almanac has forgiven one missed week of it already
alice> u
alice> ring bell
alice> d
alice> present rubbing and leaf
  The Almanac takes the bell rubbing, week 4, and writes your name on the page for week 4.
  It looks long at your feather, copies it into the margin and gives it back.
  Streak: 4 weeks.
  A leaf comes loose in your hand: leaf of week 4, streak 4.
`

// Week 5 looks at a star chart and takes a lens: alice grinds a lens,
// climbs to the Observatory, charts her star, and brings both.
const week5 = `
alice> present lens
  Still missing: your star chart from the Observatory.
alice> e
alice> s
alice> w
alice> assemble lens
alice> e
alice> e
alice> u
  == The Observatory ==
alice> dial {alice} on telescope
  You receive the star chart.
alice> d
alice> w
alice> n
alice> w
alice> present lens and leaf
  The Almanac takes the brass lens, and writes your name on the page for week 5.
  It looks long at your chart, copies it into the margin and gives it back.
  Streak: 5 weeks.
alice> i
  star chart (chart, from The Observatory)
  leaf of week 5, streak 5 (leaf, from The Almanac)
`

// Week 7: alice missed week 6 too, and the streak has used its grace, so it
// starts again. bob brings the rubbing he kept from week 2.
const week7 = `
alice> read almanac
  The Almanac lies open at week 7.
  Your streak of 5 has lapsed; this page starts a new one.
alice> u
alice> ring bell
alice> d
alice> present rubbing and leaf
  A new streak begins: 1.
  It binds your leaf of week 5, streak 5 into the new one.
  A leaf comes loose in your hand: leaf of week 7, streak 1.
bob> present rubbing
  That is the bell rubbing, week 2. The page wants one from this week, week 7.
`

// Week 8 asks to see the chart again; alice keeps it.
const week8 = `
alice> u
alice> ring bell
alice> d
alice> present rubbing and leaf
  It looks long at your chart, copies it into the margin and gives it back.
  Streak: 2 weeks.
alice> i
  star chart (chart, from The Observatory)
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

// toWeek moves the chain to the first block of week n.
func toWeek(t *testing.T, n int64) {
	t.Helper()
	h := runtime.ChainHeight()
	if h > n*almanac.WeekBlocks {
		t.Fatalf("already past week %d (height %d)", n, h)
	}
	testing.SkipHeights(n*almanac.WeekBlocks - h)
}

func TestSeason(cur realm, t *testing.T) {
	// The admin owns the Threshold. Under gno test the admin is the empty
	// address, which a test can act as only before its first SetRealm.
	for _, d := range []struct{ dir, to string }{{"north", "commons"}, {"east", "library"}, {"west", "tinker"}} {
		world.Dig(cross(cur), "threshold", d.dir, d.to, "")
	}
	code := templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", kittest.Addr("alice"), 4)
	for i, script := range []string{week0, week1, week2, week3, week4, week5, "", week7, week8} {
		if i > 0 {
			toWeek(t, int64(i))
		}
		play(cur, t, strings.ReplaceAll(script, "{alice}", code))
	}
	// The world keeps alice's flags here. (PlayerJSON lists them since
	// after the release Onyx runs, 3b45dfc; there the check is skipped.)
	if p := world.PlayerJSON("alice"); strings.Contains(p, `"progress":`) &&
		(!strings.Contains(p, `{"room":"gno.land/r/nym-warren001/rooms/almanac/v1","visits":`) ||
			!strings.Contains(p, `"solved":true,"flags":["wk=8","streak=2"]`)) {
		t.Errorf("alice's record in the Almanac: %s", p)
	}
	// Where the Almanac and the Belfry land on the map after the launch
	// layout: west of the Commons, and the Belfry by the map's search from
	// "up" (the Portal Hall and its wings are not in the cells it tries).
	for _, c := range []struct{ slug, at string }{{"almanac", `"x":-1,"y":-1,"placed":true`}, {"belfry", `"x":-2,"y":-2,"placed":true`}} {
		if j := world.RoomJSON(c.slug); !strings.Contains(j, c.at) {
			t.Errorf("%s is not at %s: %s", c.slug, c.at, j)
		}
	}
	// The room keeps nothing of its own: everything above is in the world.
	r := world.RoomJSON("almanac")
	if !strings.Contains(r, `"firstSolvers":["alice","carol"]`) {
		t.Errorf("the Almanac's first solvers: %s", r)
	}
}

// Every errand takes an item before it gives the leaf, so a player whose
// hands are full (24 items) still gets the leaf, not a leaf on the floor.
func TestFullHands(cur realm, t *testing.T) {
	toWeek(t, 13) // page 1: a rubbing
	script := "dave> @join dave\ndave> n\ndave> w\ndave> s\n"
	for i := 0; i < 23; i++ {
		script += "dave> buy trinket\n"
	}
	script += `dave> n
dave> u
dave> ring bell
  You receive the bell rubbing, week 13.
dave> d
dave> present rubbing
  A leaf comes loose in your hand: leaf of week 13, streak 1.
`
	play(cur, t, script)
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("dave")))
	out := world.Do(cross(cur), "i")
	if !strings.Contains(out, "leaf of week 13, streak 1 (leaf, from The Almanac).") || strings.Contains(out, "bell rubbing") {
		t.Errorf("dave's hands: %s", out)
	}
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("dave")))
	if strings.Contains(world.Do(cross(cur), "look"), "leaf of week") {
		t.Errorf("a leaf fell to the floor")
	}
}

// The Belfry dates its rubbings by the Almanac's week.
func TestWeek(t *testing.T) {
	if almanac.WeekBlocks != belfry.WeekBlocks {
		t.Errorf("the Almanac's week is %d blocks and the Belfry's %d", almanac.WeekBlocks, belfry.WeekBlocks)
	}
}
