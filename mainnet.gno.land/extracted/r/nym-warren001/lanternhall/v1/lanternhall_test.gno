package lanternhall

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/scene/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1" // the Cellar: what lies behind the gate
	world "gno.land/r/nym-warren001/world/v1"
)

// The room's owner digs the hall and the Cellar behind its gate.
const rooms = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east lanternhall west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig lanternhall north bare south
`

// Watch 0. gno test starts each test function at height 123.
const seven = `
t1> @join tone
t1> e
  == The Lantern Hall ==
t1> help
  This room: light, count, read.
t1> n
  The gate is shut. 0 of seven lanterns burn this watch
t1> read plaque
  Seven lanterns. Each player may light one in a watch
  The hall's page on the web shows its log
  an account that leaves the Warren and joins again is a new player here
  A watch is 24,615 blocks, about a day, and starts at a fixed height.
t1> count
  0 of seven lanterns burn this watch. The watch ends in 24492 blocks.
t1> light lantern
  You light the first lantern. 1 of seven burn this watch.
t1> light
  You have lit a lantern this watch already. One each.
t2> @join ttwo
t2> e
  Earlier here:
  tone lights the first lantern. 1 of seven burn.
t2> light
  You light the second lantern. 2 of seven burn this watch.
t3> @join tthree
t3> e
t3> light
  You light the third lantern. 3 of seven burn this watch.
t4> @join tfour
t4> e
t4> light
  You light the fourth lantern.
t5> @join tfive
t5> e
t5> light
  You light the fifth lantern.
t6> @join tsix
t6> e
t6> light
  You light the sixth lantern. 6 of seven burn this watch.
t6> n
  The gate is shut. 6 of seven lanterns burn this watch
t7> @join tseven
t7> e
t7> light
  You light the seventh lantern. 7 of seven burn this watch.
  The seventh flame catches, and the gate swings open for the seven who lit them.
# Everyone in the hall hears it, by name (the world repeats at most the
# last four lines of a room's log to a player).
t1> n
  » tsix lights the sixth lantern. 6 of seven burn.
  » tseven lights the seventh lantern. 7 of seven burn.
  » The seventh flame catches, and the gate swings open for the seven who lit them.
  You walk through the open gate.
  == The Cellar ==
t7> n
  You walk through the open gate.
# Someone who lit nothing is turned back, until they add a flame.
t8> @join teight
t8> e
t8> n
  The gate stands open, but only for those who lit a lantern this watch.
t8> light
  All seven burn. You hold your flame to the seventh, and the gate knows you now.
t8> n
  You walk through the open gate.
t8> s
t8> count
  7 of seven lanterns burn this watch.
`

// Watch 1: every flame of watch 0 is out, the gate is shut for those who
// lit it then, and the hall starts again from none.
const nextWatch = `
t1> s
  == The Lantern Hall ==
t1> n
  The gate is shut. 0 of seven lanterns burn this watch
t2> light
  You light the first lantern. 1 of seven burn this watch.
t2> count
  1 of seven lanterns burn this watch.
t1> light
  You light the second lantern. 2 of seven burn this watch.
`

// Watch 2: the two flames of watch 1 are out.
const thirdWatch = `
t3> light
  You light the first lantern. 1 of seven burn this watch.
t3> count
  1 of seven lanterns burn this watch.
`

func TestTranscript(cur realm, t *testing.T) {
	state := func() string {
		r := world.RoomJSON("lanternhall")
		i := strings.Index(r, `"state":"`) + 9
		return r[i : i+strings.Index(r[i:], `"`)]
	}
	play(cur, t, rooms+seven)
	if s := state(); !has(s, "l1=lit", "l2=lit", "l3=lit", "l4=lit", "l5=lit", "l6=lit", "l7=lit", "gate=open") {
		t.Errorf("a full hall: %s", s)
	}
	r := world.RoomJSON("lanternhall")
	if !strings.Contains(r, `"firstSolvers":["tone","tseven","teight"]`) {
		t.Errorf("those who walked through: %s", r)
	}

	testing.SetHeight(Watch)
	play(cur, t, nextWatch)
	// The old flames are out (two commands put them out, four parts at a
	// time), the first flame of watch 1 burns, and the gears show watch 1.
	if s := state(); !has(s, "l1=lit", "l2=lit", "l3=out", "l4=out", "l5=out", "l6=out", "l7=out", "gate=closed", "g1=turning") {
		t.Errorf("watch 1: %s", s)
	}

	testing.SetHeight(2 * Watch)
	play(cur, t, thirdWatch)
	if s := state(); !has(s, "l1=lit", "l2=out", "g1=turning", "g2=turning") {
		t.Errorf("watch 2: %s", s)
	}
}

// The one case the gears cannot tell apart: nothing at all happens here
// from watch 2 to watch 6, so the gears match again and the old flame is
// taken for this watch's. Any other number of whole watches is told apart.
func TestWatchLimit(cur realm, t *testing.T) {
	if world.PlayerJSON("tthree") == "null" {
		// Run on its own (-run): where TestTranscript ends, in short.
		play(cur, t, rooms+"t3> @join tthree\nt3> e\n")
		testing.SetHeight(2 * Watch)
		play(cur, t, "t3> light\n  You light the first lantern.\n")
	}
	testing.SetHeight(6 * Watch)
	play(cur, t, "t3> count\n  1 of seven lanterns burn this watch.\n")
	testing.SetHeight(7 * Watch)
	play(cur, t, "t3> count\n  0 of seven lanterns burn this watch.\n")
}

// One lantern each is a flag on the player, and Leave removes the player:
// an account that leaves and joins again lights another. The plaque and
// the package doc say so.
func TestLeaveAndJoin(cur realm, t *testing.T) {
	if world.PlayerJSON("author") == "null" { // run on its own (-run)
		play(cur, t, rooms)
	}
	testing.SetHeight(9 * Watch) // a watch no other test lights in
	play(cur, t, "tnine> @join tnine\ntnine> e\ntnine> light\n  You light the first lantern.\ntnine> light\n  One each.\n")
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("tnine")))
	world.Leave(cross(cur))
	play(cur, t, "tnine> @join tnine\ntnine> e\ntnine> light\n  You light the second lantern.\n")
}

// Every state the hall's scene can be in: no reply breaks the world's
// limits (four scene changes above all), a lighting adds exactly one
// lantern to the run, and nothing else grows or shrinks it. The height is
// in watch 2, whose gears are both turning, so the four gear states are a
// fresh hall and stale ones that need one or two gears moved. count stands
// for every reply that only tidies (go, read, a second light).
func TestEveryState(t *testing.T) {
	const h = 2 * Watch
	n := 0
	for bits := 0; bits < 1<<10; bits++ {
		var st []string
		for i := 1; i <= 7; i++ {
			if bits&(1<<(i-1)) != 0 {
				st = append(st, "l"+strconv.Itoa(i)+"=lit")
			}
		}
		if bits&(1<<7) != 0 {
			st = append(st, "gate=open")
		}
		if bits&(1<<8) != 0 {
			st = append(st, "g1=turning")
		}
		if bits&(1<<9) != 0 {
			st = append(st, "g2=turning")
		}
		before := run(st, h)
		for _, verb := range []string{"light", "count"} {
			ctx := kit.Ctx{Name: "p", Verb: verb, Height: h, Scene: st, Exits: []string{"west", "north"}}
			r, _ := answer(ctx)
			n++
			if why := kit.Validate(r, ctx); why != "" {
				t.Fatalf("%v, %s: %s", st, verb, why)
			}
			for _, s := range r.Scene {
				prop, state, _ := strings.Cut(s, "=")
				if !scene.ValidState(Scene, prop, state) {
					t.Fatalf("%v, %s: bad scene state %s", st, verb, s)
				}
			}
			after := run(merge(st, r.Scene), h)
			switch lit := verb == "light" && before < 7; {
			case lit && after != before+1:
				t.Fatalf("%v: light took the run from %d to %d (%v)", st, before, after, r.Scene)
			case !lit && after != before:
				t.Fatalf("%v, %s: the run went from %d to %d (%v)", st, verb, before, after, r.Scene)
			}
		}
	}
	t.Logf("%d replies checked", n)
}

// The scene is within the world's limits.
func TestScene(t *testing.T) {
	if why := scene.Validate(Scene); why != "" {
		t.Fatalf("the hall's scene: %s", why)
	}
	t.Logf("the hall's scene: %d bytes, %d clauses (limits %d, %d)", len(Scene), strings.Count(Scene, ";")+1, scene.MaxSpec, scene.MaxClauses)
}

// run is how many lanterns burn at height h in a hall whose scene state is
// st: the run lit from l1, if the gears show h's watch.
func run(st []string, h int64) int {
	r, _ := answer(kit.Ctx{Verb: "count", Height: h, Scene: st})
	k, _ := strconv.Atoi(r.Lines[0][:1])
	return k
}

// merge applies scene changes the way the world does.
func merge(st, changes []string) []string {
	out := append([]string{}, st...)
	for _, ch := range changes {
		k, _, _ := strings.Cut(ch, "=")
		kept := []string{}
		for _, kv := range out {
			if kk, _, _ := strings.Cut(kv, "="); kk != k {
				kept = append(kept, kv)
			}
		}
		out = append(kept, ch)
	}
	return out
}

func has(s string, parts ...string) bool {
	for _, p := range parts {
		if !strings.Contains(";"+s+";", ";"+p+";") {
			return false
		}
	}
	return true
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
