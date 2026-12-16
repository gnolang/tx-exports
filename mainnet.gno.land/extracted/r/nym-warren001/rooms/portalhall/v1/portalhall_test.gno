package portalhall

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1"  // the Cellar, a builder's room without code
	_ "gno.land/r/nym-warren001/fixtures/study/v1" // the Dusty Study, the same builder's room with code
	world "gno.land/r/nym-warren001/world/v1"
)

// deployer signs the hall's deployment in this test. Without a signer the
// room would fall back to testOwner, who also owns the fixtures, and the
// fixtures' owner plays a builder here, who must not own the hall. So the
// test sets the origin before the room's init runs: package variables are
// initialized before any init function, whatever file they are in.
var deployer = deployAs(kittest.Addr("deployer"))

func deployAs(a address) address {
	testing.SetOriginCaller(a)
	return a
}

// builder owns both fixture rooms (the fixtures name the Onyx dev key as
// their owner, which is also testOwner).
const builder = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"

// Before the hall is open, it is the deployer's alone.
const closed = `
deployer> @dig threshold south portalhall north
` + builder + `> @dig portalhall cellar bare out
  !you can only dig from a room you own, or from an open room to a room you own
`

// Once open, each builder may dig one portal from it into a room they own.
const open = `
alice> @join alice
alice> s
  == The Portal Hall ==
  A tall hall open to the stars
  Exits: north
alice> help
  This room: read, touch.
alice> read signpost
  OPEN A PORTAL.
  world.RegisterRoom
  about 50M gas and 2 GNOT of deposit
  the stewards have read it and listed it
  see gno.land/r/nym-warren001/stewards/v1
  -max-deposit 1000000ugnot, call Dig on gno.land/r/nym-warren001/world/v1
  Dig("portalhall", "cellar", "gno.land/r/you/cellar/v1", "out")
  Undig("portalhall", "cellar")
  Below, in chalk: no portal is open yet. Be the first.
alice> read
  The signpost's arms point every way at once.

# A builder digs a portal into their room, with the way back.
` + builder + `> @dig portalhall cellar bare out
alice> look
  Exits: north, cellar
alice> read signpost
  Below, in chalk: one portal is open. @exits shows where it leads.
alice> @exits
  north → The Threshold (threshold)
  cellar → The Cellar (bare)
# bob waits in the hall, and hears the portal hum as alice steps through.
bob> @join bob
bob> s
  == The Portal Hall ==
  Here: alice.
alice> go cellar
  == The Cellar ==
  Exits: out
bob> look
  » The cellar portal flares and hums, and alice steps through it.
  == The Portal Hall ==
alice> out
  == The Portal Hall ==
  Exits: north, cellar
  Here: bob.
# A portal can be entered by name, or named alone; each step hums.
alice> enter the cellar portal
  == The Cellar ==
alice> out
alice> cellar
  == The Cellar ==
alice> out
bob> look
  » The cellar portal flares and hums, and alice steps through it.
  » The cellar portal flares and hums, and alice steps through it.
  == The Portal Hall ==

# One portal each: a second is refused, whatever it leads to.
` + builder + `> @dig portalhall study study
  !you already have an exit from portalhall; an open room gives each builder one
# Only into a room of your own: mallory owns neither.
mallory> @dig portalhall study study
  !you can only dig from a room you own, or from an open room to a room you own
# Not over a portal that is already there.
deployer> @dig portalhall cellar study
  !portalhall already has an exit cellar
# The hall's owner is not limited.
deployer> @dig portalhall east study
alice> look
  Exits: north, cellar, east
alice> read
  Below, in chalk: two portals are open. @exits shows where each one leads.

# Scenery, and what the room does not know.
alice> touch the portal
  cool as glass
alice> enter the portal
  Open portals are exits: type @exits to see where each one leads, then go <its name> (or enter <its name>).
alice> step through
  type @exits
  (or enter <its name>)
alice> x crystals
  brightest where the portals hum
alice> look at the statue
  Two stone rabbits
alice> x signpost
  OPEN A PORTAL.
  two portals are open
alice> touch
  Touch what?
alice> touch signpost
  You can't touch that here.
alice> read book
  You can't read that here.
alice> x ceiling
  You see nothing special.
alice> go garden
  You can't go that way.
alice> garden
  "garden" is not a command here.
# The way back north is no portal, and makes no sound.
alice> n
  == The Threshold ==
  Exits: south
bob> look
  == The Portal Hall ==
  Exits: north, cellar, east
`

func TestTranscript(cur realm, t *testing.T) {
	play(cur, t, closed)
	// The launch script opens the hall once it is dug in (kittest has no
	// directive for SetOpen, which only the room's owner may call).
	testing.SetRealm(testing.NewUserRealm(deployer))
	world.SetOpen(cross(cur), "portalhall", true)
	play(cur, t, open)
}

// play is kittest's canonical loop.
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

// After the transcript: the hall is the deployer's, open, and its exits
// were dug by the three accounts above. Its log holds the three steps
// through the cellar portal, as the room's words, and nothing for the walk
// back north.
func TestRecord(t *testing.T) {
	r := world.RoomJSON("portalhall")
	if n := strings.Count(r, `"name":"","kind":"echo","text":"The cellar portal flares and hums, and alice steps through it."`); n != 3 ||
		strings.Count(r, `"kind":"echo"`) != 3 {
		t.Errorf("the hall's log has %d portal echoes, want 3 and no others: %s", n, r)
	}
	for _, want := range []string{
		`"owner":"` + deployer.String() + `"`, `"open":true`, `"listed":true`, `"handler":true`, `"describe":false`,
		`"exits":[{"dir":"north","to":"gno.land/r/nym-warren001/world/v1","slug":"threshold"},` +
			`{"dir":"cellar","to":"gno.land/r/nym-warren001/fixtures/bare/v1","slug":"bare"},` +
			`{"dir":"east","to":"gno.land/r/nym-warren001/fixtures/study/v1","slug":"study"}]`,
	} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON lacks %s: %s", want, r)
		}
	}
}

// The signpost and its count fit one reply, for every count of portals a
// hall can have (12 exits at most, north among them or not).
func TestText(t *testing.T) {
	if len(signpost())+1 > kit.MaxLines {
		t.Errorf("%d lines in one reply", len(signpost())+1)
	}
	for _, l := range signpost() {
		if len(l) > kit.MaxLineLen {
			t.Errorf("line of %d bytes: %s", len(l), l)
		}
	}
	words := []string{"two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"}
	for i, w := range words {
		if got := number(i + 2); got != w {
			t.Errorf("number(%d) = %q, want %q", i+2, got, w)
		}
	}
	exits := []string{"north"}
	for n := 0; n <= 12; n++ {
		if l := portals(exits); len(l) > kit.MaxLineLen || (n > 1 && !strings.Contains(l, " "+number(n)+" portals")) {
			t.Errorf("%d portals: %q", n, l)
		}
		exits = append(exits, "p"+number(n+2))
	}
	if l := portals([]string{"east"}); !strings.Contains(l, "one portal is open") {
		t.Errorf("a hall without north: %q", l)
	}
}
