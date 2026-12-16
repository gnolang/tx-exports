package templates

import (
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

var lectern = Riddle{
	Prop:     "book",
	Noun:     "lectern",
	Question: "I follow you all day but vanish at noon. What am I?",
	Answers:  []string{"a shadow", "your shadow"},
	Reward:   kit.Grant{Kind: "feather", Name: "silver feather", Note: "It hums near brass."},
	Solves:   true,
}

func TestRiddleStateMachine(t *testing.T) {
	s := newSim(t, lectern)
	expect(t, s.say(alice, "read lectern"), "I follow you all day")
	expect(t, s.say(alice, "examine book"), "I follow you all day") // by its Prop too

	r, _ := s.do(alice, "answer the sun")
	if r.Lines[0] != "That is not the answer." || len(r.Grants)+len(r.Flags) != 0 || r.Solved {
		t.Fatalf("wrong answer: %+v", r)
	}
	r, _ = s.do(alice, "answer A SHADOW!")
	expect(t, r.Lines[0], "That's it! The riddle is solved.")
	expect(t, r.Lines[1], "You receive the silver feather.")
	if len(r.Grants) != 1 || r.Grants[0].Kind != "feather" || !r.Solved {
		t.Fatalf("right answer: %+v", r)
	}
	if s.flag(alice, "riddle-lectern") != "solved" || lectern.FlagKey() != "riddle-lectern" || !s.solved[alice] {
		t.Fatalf("flags %v", s.flags[alice])
	}

	// Once per player.
	r, _ = s.do(alice, "answer shadow")
	if r.Lines[0] != "You have already solved the riddle." || len(r.Grants) != 0 || r.Solved {
		t.Fatalf("second answer: %+v", r)
	}
	expect(t, s.say(alice, "read lectern"), "I follow you", "You have already solved it.")

	// Bob starts from scratch and may answer with the other wording.
	expect(t, s.say(bob, "read lectern"), "What am I?")
	if lectern.Solved(s.ctx(bob, "look")) {
		t.Fatal("bob has not solved it")
	}
	r, _ = s.do(bob, "answer your shadow")
	if len(r.Grants) != 1 || !s.solved[bob] {
		t.Fatal("bob's answer")
	}
}

func TestRiddleNormalizesAnswers(t *testing.T) {
	q := Riddle{Noun: "stone", Answers: []string{"It's an Echo", "breath"}, Right: "Yes.", Wrong: "No."}
	for guess, right := range map[string]bool{
		"answer its echo":       true,
		"answer it's an echo!":  true,
		"answer IT'S, AN ECHO.": true,
		"answer echo":           false,
		"answer breath":         true,
		"answer a breath?":      true,
		"answer breaths":        false,
		"answer 'breath'":       true,
	} {
		r, _ := newSim(t, q).do(alice, guess)
		if (r.Lines[0] == "Yes.") != right {
			t.Errorf("%q: got %q", guess, r.Lines[0])
		}
	}

	// An answer written with a non-ASCII space (an IME's ideographic space)
	// still matches the words the grammar split it into.
	r, _ := newSim(t, Riddle{Answers: []string{"日本\u3000語"}, Right: "Yes."}).do(alice, "answer 日本 語")
	if r.Lines[0] != "Yes." {
		t.Errorf("ideographic space: got %q", r.Lines[0])
	}
}

func TestRiddleDefaults(t *testing.T) {
	s := newSim(t, Riddle{Prop: "statue", Answers: []string{"time"}})
	expect(t, s.say(alice, "read statue"), "The words on the statue have worn away.")
	expect(t, s.say(alice, "answer"), "Answer what?")
	expect(t, s.say(alice, "answer the"), "Answer what?")
	r, _ := s.do(alice, "answer time")
	if len(r.Lines) != 1 || len(r.Grants) != 0 || r.Solved || s.flag(alice, "riddle-statue") != "solved" {
		t.Fatalf("no reward, no solve: %+v", r)
	}
}

func TestRiddleIgnores(t *testing.T) {
	s := newSim(t, lectern)
	for _, line := range []string{"look", "read", "read sign", "examine feather", "take book", "say shadow", "guess shadow", "open book"} {
		s.pass(alice, line)
	}
}

func TestRiddleConfig(t *testing.T) {
	c := kit.Ctx{Verb: "answer", Args: []string{"x"}}
	panics(t, `Riddle "riddle": no Answers`, func() { Riddle{}.Handle(c) })
	panics(t, `answer "the" has no words`, func() { Riddle{Answers: []string{"fire", "the"}}.Handle(c) })
	panics(t, `item kind "Feather!"`, func() {
		Riddle{Answers: []string{"x"}, Reward: kit.Grant{Kind: "Feather!"}}.Handle(kit.Ctx{Verb: "read", Args: []string{"riddle"}})
	})
}
