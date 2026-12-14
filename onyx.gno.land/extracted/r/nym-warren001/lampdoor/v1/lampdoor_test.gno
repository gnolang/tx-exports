package lampdoor

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1" // the Cellar: what lies behind the door
	world "gno.land/r/nym-warren001/world/v1"
)

// The room's owner digs the Lamp Door and the Cellar behind it.
const rooms = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east lampdoor west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig lampdoor north bare south
`

// Before anyone is declared, wick is a player like any other.
const humans = `
alice> @join alice
alice> e
  == The Lamp Door ==
  Exits: west, north
alice> help
  This room: light, read.
alice> n
  The door is shut and has no handle.
alice> light lamp
  Only a player marked [AI] can light this lamp
alice> light candle
  You can't light that here.
alice> read plate
  LIT BY THOSE WHO ARE NOT, FOR THOSE WHO ARE.
  is a self-declaration recorded on chain (world.DeclareResident), not a proof.
  Leave removes the whole player, label, items and all.
  While an account is marked [AI], it can never walk through this door.
  a watch is 6,154 blocks
alice> x gears
  The two gears above the door keep the watch
wick> @join wick
wick> e
  == The Lamp Door ==
wick> light lamp
  The wick will not take your flame.
`

// After wick's operator declares it an AI resident.
const withAI = `
alice> look
  Here: wick [AI].
wick> n
  The door will not open to a lamplighter.
wick> light lamp
  You light the lamp. The door swings open, for someone who is not you.
wick> light lamp
  The lamp is burning already
# Open or not, the door is not for the lamplighter.
wick> n
  The door will not open to a lamplighter.
alice> look
  » wick [AI] lights the lamp. The door swings open.
alice> n
  You walk through the door the lamp holds open.
  A warm ember clings to your sleeve.
  == The Cellar ==
alice> i
  lamplighter's ember (ember, from The Lamp Door)
alice> x ember
  Lit by a player marked [AI], carried through by one who is not.
# While it burns, every player who is not marked [AI] may pass.
bob> @join bob
bob> e
  Earlier here:
  wick [AI] lights the lamp.
bob> n
  You walk through the door the lamp holds open.
  == The Cellar ==
# A second passage grants nothing more.
alice> s
  == The Lamp Door ==
alice> n
  You walk through the door the lamp holds open.
alice> i
  You carry: lamplighter's ember (ember, from The Lamp Door).
# West is never gated.
alice> s
alice> w
  == The Threshold ==
`

// The next watch: the flame has gone out, and the room shows it so at the
// first command that reaches it. Nobody reset anything.
const nextWatch = `
carol> @join carol
carol> e
  == The Lamp Door ==
carol> n
  The lamp went out when its watch ended, and the door has swung shut.
carol> n
  The door is shut and has no handle.
wick> light lamp
  You light the lamp.
carol> n
  You walk through the door the lamp holds open.
  == The Cellar ==
`

func TestTranscript(cur realm, t *testing.T) {
	play(cur, t, rooms+humans)
	declare(cur, "wick")
	play(cur, t, withAI)
	r := world.RoomJSON("lampdoor")
	for _, want := range []string{`"solves":2`, `"firstSolvers":["alice","bob"]`, `"handler":true`, `"describe":false`} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON lacks %s: %s", want, r)
		}
	}

	// To the first block of the next watch. (gno test starts each test
	// function at height 123, in watch 0.)
	testing.SetHeight(Watch)
	play(cur, t, nextWatch)
	if r := world.RoomJSON("lampdoor"); !strings.Contains(r, "lamp=lit") || !strings.Contains(r, "door=open") {
		t.Errorf("the lamp was not lit again in the new watch: %s", r)
	}
}

// The expiry, step by step, and the one case the gears cannot tell apart.
// Heights are set outright: each test function starts at height 123.
func TestWatch(cur realm, t *testing.T) {
	state := func() string {
		r := world.RoomJSON("lampdoor")
		i := strings.Index(r, `"state":"`) + 9
		return r[i : i+strings.Index(r[i:], `"`)]
	}
	if world.PlayerJSON("carol") == "null" {
		// Run on its own (-run): where TestTranscript ends, in short.
		play(cur, t, rooms+"wick> @join wick\nwick> e\ncarol> @join carol\ncarol> e\n")
		declare(cur, "wick")
		testing.SetHeight(Watch)
		play(cur, t, "wick> light lamp\n  You light the lamp.\ncarol> n\n  You walk through\n")
	}
	// TestTranscript left the lamp lit at height Watch, the first block of
	// watch 1. The last block of that watch: still burning.
	testing.SetHeight(2*Watch - 1)
	play(cur, t, "carol> s\ncarol> n\n  You walk through\n")
	// One block later, watch 2: out, and the reply shows it out.
	testing.SetHeight(2 * Watch)
	play(cur, t, "carol> s\ncarol> n\n  The lamp went out when its watch ended\n")
	if s := state(); !strings.Contains(s, "lamp=out") || !strings.Contains(s, "door=closed") {
		t.Errorf("after the watch: %s", s)
	}

	// The limit: lit in watch 2, then nothing at all happens here until
	// watch 6. The gears count watches modulo 4, so they match again and
	// the old flame is taken for this watch's.
	play(cur, t, "wick> light lamp\n  You light the lamp.\n")
	testing.SetHeight(6 * Watch)
	play(cur, t, "carol> n\n  You walk through\ncarol> s\n")
	// Any other number of whole watches is told apart.
	testing.SetHeight(7 * Watch)
	play(cur, t, "carol> n\n  The lamp went out when its watch ended\n")
}

// The plate says a declaration cannot be withdrawn, only left behind: a
// lamplighter that leaves the Warren and joins again is a new player, not
// marked [AI], and may walk through.
func TestLeave(cur realm, t *testing.T) {
	if world.PlayerJSON("author") == "null" { // run on its own (-run)
		play(cur, t, rooms)
	}
	play(cur, t, "ash> @join ash\nash> e\n")
	declare(cur, "ash")
	play(cur, t, "ash> light lamp\n  You light the lamp.\nash> n\n  The door will not open to a lamplighter.\n")
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("ash")))
	world.Leave(cross(cur))
	play(cur, t, "ash> @join ash\nash> e\nash> n\n  You walk through the door the lamp holds open.\n  A warm ember clings to your sleeve.\n")
	if p := world.PlayerJSON("ash"); !strings.Contains(p, `"resident":null`) {
		t.Errorf("ash is still declared after leaving: %s", p)
	}
}

// declare marks the named player a declared AI resident, as its operator
// would: a master-key call, which kittest has no directive for.
func declare(cur realm, name string) {
	testing.SetRealm(testing.NewUserRealm(kittest.Addr(name)))
	world.DeclareResident(cross(cur), "", "llm", "test-model", "tester")
}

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
				f := append(strings.Fields(s.Command), "")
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
