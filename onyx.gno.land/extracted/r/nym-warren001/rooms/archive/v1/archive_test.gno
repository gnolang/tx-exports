package archive

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/commons/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/lightwell/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// The rooms' owner digs them together. Under gno test the Threshold gives
// each builder one exit, so everything hangs off the library: on chain the
// launch digs the Threshold's exits and the archive is dug from the
// library's trapdoor, as here.
const layout = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east library west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library north tinker south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig tinker north commons south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library down archive up
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig archive north lightwell south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library east mimic west
`

// pins walks the launch rooms and checks that every answer the Archivist
// takes is in what those rooms say. The launch rooms are frozen on chain,
// so this holds for as long as their code does; if a launch room's text is
// ever changed in this repository, this is what fails.
const pins = `
reader> @join reader
reader> e
  == The Lamplit Library ==
  a ginger cat sleeps in their warmth
reader> x statue
  A stone rabbit reads a stone book.
reader> x shelves
  a ninety-volume history of weather
reader> x globe
  Someone has inked a tiny rabbit
reader> x cat
  A ginger cat sleeps curled by the candles
reader> n
  == The Tinker's Workshop ==
reader> x toolbox
  chalked on the lid: TOOLS STAY.
reader> x clock
  wound with the brass key
reader> n
  == The Commons ==
  watched by a stone rabbit
reader> x fountain
  A stone rabbit leans over the water
reader> eat soup
  it is mostly leeks
reader> drink
  tastes faintly of stone
reader> x warden
  A red ledger of names is tucked under one arm
`

// quest is the Star Chart for alice, then the Archivist's three questions.
// {bearing} is her star's; {q1} to {q3} and {a1} to {a3} are her questions
// and their answers (TestTranscript).
const quest = `
alice> @join alice
alice> e
alice> d
  == The Archivist's Door ==
  Talk to the archivist.
  Exits: up
alice> talk to archivist
  I keep the records of those who have charted a star.
alice> u
alice> answer star
  You receive the silver feather.
alice> read atlas
  bearing {bearing}.
alice> n
alice> assemble lens
  You receive the brass lens.
alice> s
alice> u
  == The Observatory ==
  nothing overhead but stars
  an owl keeps watch from the parapet.
alice> x moss
  Moss has grown over the roof's old flagstones
alice> dial {bearing} on telescope
  You receive the star chart.
alice> d
alice> d
  == The Archivist's Door ==
  Exits: up, north
alice> n
  The iron door does not move.
alice> talk to archivist
  You have charted a star, so you know how to look.
  "Question 1 of three: {q1}" (answer <words>)
alice> answer
  Answer what? "Question 1 of three
alice> answer nothing at all
  "No," says the Archivist. "Look again, and look closely." "Question 1 of three: {q1}"
alice> answer surely {a1}
  "Just so," says the Archivist.
  "Question 2 of three: {q2}"
alice> ask archivist
  "Question 2 of three: {q2}"
alice> {a2}
  "Just so,"
  "Question 3 of three: {q3}"
alice> answer {a3}
  "Three for three," says the Archivist, and the iron door grinds open to the north.
  Neither came back to tidy up.
  A reader's card slides out of a drawer. It is yours.
alice> talk to archivist
  You have answered, reader
alice> answer {a3}
  You have answered, reader
alice> x card
  reader's card — card #
  made by The Archivist's Door (gno.land/r/nym-warren001/rooms/archive/v1). Admits alice to the archive's stacks.

# bob, with no chart, then with a look-alike from the mimic's stall.
bob> @join bob
bob> e
bob> d
  Earlier here:
  » alice answers the Archivist's third question. The iron door grinds open, and a card slides from a drawer.
  alice solved The Archivist's Door.
bob> owl
  "owl" is not a command here.
bob> answer owl
  Come back with your chart from the observatory
bob> n
  The iron door does not move.
bob> u
bob> e
bob> buy chart
  The mimic unrolls a star chart.
bob> w
bob> d
bob> talk to archivist
  That was not drawn in the observatory.

# alice hands bob her chart: answered is answered, and the true chart
# counts for bob beside his look-alike.
alice> give star chart to bob
  You give the star chart to bob.
alice> talk to archivist
  You have answered, reader
bob> talk to archivist
  You have charted a star, so you know how to look.
alice> n
  == The Lightwell ==
alice> s
  == The Archivist's Door ==
alice> go through door
  == The Lightwell ==
`

func TestTranscript(cur realm, t *testing.T) {
	alice := kittest.Addr("alice")
	qs := asked(path, alice)
	r := strings.NewReplacer("{bearing}", templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", alice, 4))
	pairs := []string{}
	for i, q := range qs {
		text, answers := question(q)
		n := string(rune('1' + i))
		pairs = append(pairs, "{q"+n+"}", text, "{a"+n+"}", answers[0])
	}
	t.Logf("alice's questions: %v", qs)
	script := strings.NewReplacer(pairs...).Replace(r.Replace(layout + pins + quest))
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
	if p := world.PlayerJSON("alice"); !strings.Contains(p, `"solves":4`) {
		t.Errorf("alice has not solved the library, the tinker's, the observatory and the archive: %s", p)
	}
}

// path is this realm's, as the world passes it to the handler (ctx.Room).
const path = "gno.land/r/nym-warren001/rooms/archive/v1"

// After "answer", up to two words may come before the answer; typed on its
// own, a word must be the answer exactly.
func TestRight(t *testing.T) {
	stone := []string{"stone"}
	for _, c := range []struct {
		words string
		lead  bool
		want  bool
	}{
		{"stone", false, true},
		{"stone", true, true},
		{"faintly of stone", true, true},
		{"of stone", true, true},
		{"examine stone", false, false},
		{"it is faintly stone", true, false},
		{"stone cold", true, false},
	} {
		w := strings.Fields(c.words)
		if got := right(stone, w[0], w[1:], c.lead); got != c.want {
			t.Errorf("right(%q, lead %v) = %v", c.words, c.lead, got)
		}
	}
	if _, answers := question(2); !right(answers, "ninety", []string{"volumes"}, true) {
		t.Errorf("ninety volumes is not an answer to question 2")
	}
}

// Every player gets three different questions, from all twelve, and every
// question takes at least one answer.
func TestAsked(t *testing.T) {
	seen := map[int]int{}
	for i := 0; i < 120; i++ {
		qs := asked(path, kittest.Addr("p"+string(rune('a'+i%26))+string(rune('a'+(i/26)%26))))
		if qs[0] == qs[1] || qs[0] == qs[2] || qs[1] == qs[2] {
			t.Fatalf("a repeated question: %v", qs)
		}
		for _, q := range qs {
			if q < 0 || q >= questions {
				t.Fatalf("question %d out of range", q)
			}
			seen[q]++
		}
	}
	if len(seen) != questions {
		t.Errorf("120 players were asked %d of the %d questions", len(seen), questions)
	}
	for i := 0; i < questions; i++ {
		q, answers := question(i)
		if q == "" || len(answers) == 0 {
			t.Errorf("question %d: %q %v", i, q, answers)
		}
		for _, a := range answers {
			if strings.ToLower(a) != a || strings.TrimSpace(a) != a {
				t.Errorf("question %d: the grammar lowers and splits what players type, so %q can never match", i, a)
			}
		}
	}
}
