package templates

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

const (
	observatory = "gno.land/r/nym-warren001/rooms/observatory/v1"
	library     = "gno.land/r/nym-warren001/rooms/library/v1"
)

func TestCodeGolden(t *testing.T) {
	// Computed outside Gno, so a web client can reproduce them:
	//   printf '%s|%s' "$room" "$addr" | shasum -a 256 | tr -d a-f | cut -c1-8
	cases := []struct {
		room  string
		actor address
		want  string
	}{
		{observatory, alice, "63035496"},
		{library, alice, "69356125"},
		{observatory, bob, "11120478"},
		{library, bob, "38161239"},
	}
	for _, c := range cases {
		for n := MinDigits; n <= MaxDigits; n++ {
			if got := Code(c.room, c.actor, n); got != c.want[:n] {
				t.Errorf("Code(%s, %s, %d) = %q, want %q", c.room, c.actor, n, got, c.want[:n])
			}
		}
	}
}

func TestCodeShape(t *testing.T) {
	seen := map[string]bool{}
	rooms := []string{observatory, library, roomPath, forgePath, fakePath}
	for _, room := range rooms {
		for _, actor := range []address{alice, bob} {
			code := Code(room, actor, 8)
			if len(code) != 8 || !isDigits(code) {
				t.Fatalf("Code = %q", code)
			}
			if Code(room, actor, 8) != code {
				t.Fatal("Code is not deterministic")
			}
			seen[code] = true
		}
	}
	if len(seen) != 2*len(rooms) {
		t.Fatal("codes must differ per room and per actor")
	}
	panics(t, "Code needs 3 to 8 digits", func() { Code(library, alice, 2) })
	panics(t, "Code needs 3 to 8 digits", func() { Code(library, alice, 9) })
}

func TestLockStateMachine(t *testing.T) {
	scope := Lock{
		Name:   "brass dial",
		Noun:   "telescope",
		Reward: kit.Grant{Kind: "chart", Name: "star chart"},
		Move:   "up",
		Solves: true,
	}
	s := newSim(t, chain{scope, walker{}}, "up", "down")
	code := Code(roomPath, alice, 4)
	wrong := Code(roomPath, bob, 4) // bob's code is not alice's

	expect(t, s.say(alice, "go up"), "The brass dial is locked.")
	expect(t, s.say(alice, "dial on telescope"), "The brass dial takes a 4-digit code.")
	expect(t, s.say(alice, "dial 12345 on telescope"), "takes a 4-digit code")
	expect(t, s.say(alice, "dial "+wrong+" on telescope"), "The brass dial does not budge.")
	if len(s.flags[alice]) != 0 {
		t.Fatal("wrong codes store nothing")
	}

	r, _ := s.do(alice, "dial "+code+" on telescope")
	expect(t, strings.Join(r.Lines, "\n"), "The brass dial clicks open.", "You receive the star chart.")
	if len(r.Grants) != 1 || !r.Solved || r.Move != "up" || s.flag(alice, "lock-brass-dial") != "open" {
		t.Fatalf("right code: %+v", r)
	}
	if scope.FlagKey() != "lock-brass-dial" || !scope.IsOpen(s.ctx(alice, "look")) {
		t.Fatal("FlagKey/IsOpen")
	}

	// Open for good: no second reward, the way stays open.
	r, _ = s.do(alice, "enter "+code+" on telescope")
	if r.Lines[0] != "The brass dial is already open." || len(r.Grants) != 0 || r.Solved || r.Move != "up" {
		t.Fatalf("again: %+v", r)
	}
	if r, _ := s.do(alice, "go up"); r.Move != "up" {
		t.Fatal("go up once open")
	}

	// Bob needs his own code.
	expect(t, s.say(bob, "dial "+code), "does not budge")
	expect(t, s.say(bob, "go up"), "locked")
	if r, _ := s.do(bob, "enter "+wrong); r.Move != "up" {
		t.Fatal("bob's own code")
	}
}

func TestLockInput(t *testing.T) {
	code := Code(roomPath, alice, 5)
	safe := Lock{Noun: "safe", Digits: 5, Right: "Click.", Wrong: "Nope."}
	spaced := code[:2] + " " + code[2:4] + " " + code[4:]
	for _, line := range []string{
		"dial " + code, "enter " + code, "dial " + code + " on safe", "enter code " + code + " into safe",
		"dial " + spaced + " on safe",
	} {
		if got := newSim(t, safe).say(alice, line); got != "Click." {
			t.Errorf("%q: %q", line, got)
		}
	}
	s := newSim(t, safe)
	for _, line := range []string{
		"enter", "enter portal", "enter " + code + " on telescope", "dial " + code + " on phone",
		"look", "open safe", "go up", "turn dial",
	} {
		s.pass(alice, line)
	}
	expect(t, s.say(alice, "dial"), "The safe takes a 5-digit code.")
	expect(t, s.say(alice, "dial 0"), "takes a 5-digit code")
}

func TestLockDefaults(t *testing.T) {
	s := newSim(t, Lock{}, "north")
	code := Code(roomPath, bob, 4)
	expect(t, s.say(bob, "dial 0000"), "The lock does not budge.")
	r, _ := s.do(bob, "dial "+code+" on lock")
	if r.Lines[0] != "The lock clicks open." || r.Move != "" || r.Solved || len(r.Grants) != 0 {
		t.Fatalf("defaults: %+v", r)
	}
	s.pass(bob, "go north") // no Move: the lock gates nothing

	// A Move through an exit the room does not have never moves.
	s = newSim(t, Lock{Move: "vault"}, "north")
	r, _ = s.do(alice, "dial "+Code(roomPath, alice, 4))
	if r.Move != "" || r.Lines[0] != "The lock clicks open." {
		t.Fatalf("missing exit: %+v", r)
	}
	expect(t, s.say(alice, "go vault"), "You can't go that way.")
}

func TestLockConfig(t *testing.T) {
	c := kit.Ctx{Verb: "dial", Args: []string{"123"}}
	panics(t, "Digits must be 3 to 8", func() { Lock{Digits: 2}.Handle(c) })
	panics(t, "Digits must be 3 to 8", func() { Lock{Digits: 12}.Handle(c) })
	panics(t, "Move must be an exit name", func() { Lock{Move: "Up There"}.Handle(c) })
	panics(t, `item kind "Star Chart"`, func() { Lock{Reward: kit.Grant{Kind: "Star Chart"}}.Handle(c) })
}
