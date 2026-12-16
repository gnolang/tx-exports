package templates

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

var warden = Dialogue{
	NPC: "the Warden",
	Nodes: []Node{
		{ID: "hello", Text: `The Warden looks up. "Lost, traveller?"`, Options: []Option{
			{Key: "1", Text: "How do I play?", Next: "play"},
			{Key: "2", Text: "May I have a map?", Next: "hello", Flag: "asked-map",
				Grant: kit.Grant{Kind: "map", Name: "warren map", Note: "Rooms drawn by many hands."}},
			{Key: "3", Text: "Goodbye."},
		}},
		{ID: "play", Text: `"Type what you want to do: look, go north, open chest."`, Options: []Option{
			{Key: "1", Text: "And building?", Next: "build", Flag: "mood=curious"},
			{Key: "2", Text: "Thanks.", Next: "hello"},
		}},
		{ID: "build", Text: `"Deploy a realm and dig a door to it. Off you go."`},
	},
}

func TestDialogueStateMachine(t *testing.T) {
	s := newSim(t, warden)

	r, _ := s.do(alice, "talk to warden")
	expect(t, strings.Join(r.Lines, "\n"), "Lost, traveller?", "[1] How do I play?", "[2] May I have a map?", "[3] Goodbye.", "(choose 1, 2 or 3)")
	if s.flag(alice, "talk-warden") != "hello" || warden.FlagKey() != "talk-warden" {
		t.Fatalf("flags %v", s.flags[alice])
	}
	if r, _ := s.do(alice, "talk"); len(r.Flags) != 0 {
		t.Fatal("talking again at the same node writes nothing")
	}

	expect(t, s.say(alice, "choose 9"), "Choose 1, 2 or 3.")
	expect(t, s.say(alice, "choose 1"), "You: How do I play?", "Type what you want to do", "[1] And building?", "[2] Thanks.")
	if s.flag(alice, "talk-warden") != "play" {
		t.Fatal("moved to play")
	}

	// A node without options ends the conversation; the option's flag stays.
	expect(t, s.say(alice, "choose option 1"), "You: And building?", "Off you go.")
	if s.flag(alice, "talk-warden") != "" || s.flag(alice, "mood") != "curious" {
		t.Fatalf("flags %v", s.flags[alice])
	}
	s.pass(alice, "choose 1") // no open conversation, nothing to choose from

	// The next talk starts over.
	expect(t, s.say(alice, "talk to warden"), "Lost, traveller?")
	r, _ = s.do(alice, "choose 2")
	expect(t, strings.Join(r.Lines, "\n"), "You: May I have a map?", "The Warden gives you the warren map.", "Lost, traveller?")
	if len(r.Grants) != 1 || r.Grants[0].Kind != "map" || s.flag(alice, "got-map") != "1" || s.flag(alice, "asked-map") != "1" {
		t.Fatalf("gift: %+v flags %v", r, s.flags[alice])
	}
	r, _ = s.do(alice, "choose 2")
	if len(r.Grants) != 0 {
		t.Fatal("the gift is once per player")
	}
	expect(t, r.Lines[1], "The Warden has already given you the warren map.")

	r, _ = s.do(alice, "choose 3")
	expect(t, strings.Join(r.Lines, "\n"), "You: Goodbye.", "The Warden nods.")
	if s.flag(alice, "talk-warden") != "" {
		t.Fatal("goodbye closes the conversation")
	}
}

func TestDialoguePerPlayer(t *testing.T) {
	s := newSim(t, warden)
	s.say(alice, "talk to warden")
	s.say(alice, "choose 1")
	s.pass(bob, "choose 1") // alice's conversation is not bob's
	expect(t, s.say(bob, "talk warden"), "Lost, traveller?")
	r, _ := s.do(bob, "choose 2")
	if len(r.Grants) != 1 {
		t.Fatal("bob gets his own map")
	}
	if s.flag(alice, "talk-warden") != "play" || s.flag(bob, "talk-warden") != "hello" {
		t.Fatal("conversations are per player")
	}
}

func TestDialogueTwoCharacters(t *testing.T) {
	cook := Dialogue{NPC: "Cook", Nodes: []Node{{ID: "pot", Text: "Stir?", Options: []Option{
		{Key: "1", Text: "Stir.", Next: "pot", Grant: kit.Grant{Kind: "soup"}},
	}}}}
	s := newSim(t, chain{warden, cook})
	s.pass(alice, "talk to baker")
	expect(t, s.say(alice, "talk to cook"), "Stir?")
	// "choose" goes to the character alice is talking to, not the first in line.
	r, _ := s.do(alice, "choose 1")
	expect(t, strings.Join(r.Lines, "\n"), "You: Stir.", "Cook gives you the soup.")
	if s.flag(alice, "talk-warden") != "" {
		t.Fatal("never talked to the warden")
	}
	expect(t, s.say(alice, "talk"), "Lost, traveller?") // a bare talk reaches the first

	// Turning to another character ends the conversation with the first, so
	// "choose" answers the one whose options the player is looking at.
	s = newSim(t, chain{warden, cook})
	s.say(alice, "talk to warden")
	r, _ = s.do(alice, "talk to cook")
	if len(r.Flags) != 2 || s.flag(alice, "talk-warden") != "" || s.flag(alice, "talk-cook") != "pot" {
		t.Fatalf("talking to the cook: reply flags %v, stored %v", r.Flags, s.flags[alice])
	}
	expect(t, s.say(alice, "choose 1"), "You: Stir.")
	s.say(alice, "talk to warden")
	expect(t, s.say(alice, "choose 1"), "You: How do I play?")
	if s.flag(alice, "talk-cook") != "" {
		t.Fatalf("talking to the warden should end the cook's conversation: %v", s.flags[alice])
	}
}

func TestDialogueHangUp(t *testing.T) {
	// However many conversations the stored flags hold open, a talk stays
	// within kit.MaxFlagSets (sim.do validates the reply), closes only
	// conversation keys, and repeated talks close the rest.
	s := newSim(t, warden)
	s.flags[alice] = []string{"talk-a=x", "talkative=1", "talk-b=x", "talk-c=x", "talk-d=x", "talk-e=x", "talk=x"}
	r, _ := s.do(alice, "talk to warden")
	if len(r.Flags) != kit.MaxFlagSets || r.Flags[0] != "talk-warden=hello" {
		t.Fatalf("flag changes %v", r.Flags)
	}
	s.say(alice, "talk to warden")
	s.say(alice, "talk to warden")
	if got := strings.Join(s.flags[alice], " "); got != "talkative=1 talk-warden=hello" {
		t.Fatalf("flags after talking: %q", got)
	}
}

func TestDialogueDefaults(t *testing.T) {
	s := newSim(t, Dialogue{})
	expect(t, s.say(alice, "talk"), "The stranger has nothing to say.")
	d := Dialogue{NPC: "owl", Nodes: []Node{{ID: "a", Options: []Option{{Key: "x"}}}}}
	s = newSim(t, d)
	expect(t, s.say(alice, "talk to owl"), "Owl says nothing.", "[x] ...", "(choose x)")
	expect(t, s.say(alice, "choose x"), "You: x", "Owl nods.")
}

func TestDialogueStaleNode(t *testing.T) {
	// The room was updated and the node the player stood at is gone.
	// The choice was among options the player can no longer see, so it is
	// not acted on: the conversation starts again.
	s := newSim(t, warden)
	s.flags[alice] = []string{"talk-warden=removed"}
	r, _ := s.do(alice, "choose 2")
	expect(t, strings.Join(r.Lines, "\n"), "Lost, traveller?", "(choose 1, 2 or 3)")
	if len(r.Grants) != 0 || s.flag(alice, "talk-warden") != "hello" || s.flag(alice, "asked-map") != "" {
		t.Fatalf("stale node: %+v, flags %v", r, s.flags[alice])
	}
	expect(t, s.say(alice, "choose 1"), "You: How do I play?")

	s = newSim(t, Dialogue{NPC: "owl"})
	s.flags[alice] = []string{"talk-owl=a"}
	r, _ = s.do(alice, "choose 1")
	if r.Flags[0] != "talk-owl=" {
		t.Fatal("a conversation with nothing left to say is closed")
	}

	// The node the player stood at lost its options: there is nothing to
	// choose, so the character says their piece and the conversation ends.
	s = newSim(t, warden)
	s.flags[alice] = []string{"talk-warden=build"}
	r, _ = s.do(alice, "choose 1")
	expect(t, strings.Join(r.Lines, "\n"), "Off you go.")
	if s.flag(alice, "talk-warden") != "" {
		t.Fatalf("stale option-less node: %+v, flags %v", r, s.flags[alice])
	}
}

func TestDialogueIgnores(t *testing.T) {
	s := newSim(t, warden)
	for _, line := range []string{"look", "talk to", "talk to cook", "choose 1", "ask warden", "say hello", "greet warden"} {
		s.pass(alice, line)
	}
}

func TestDialogueConfig(t *testing.T) {
	talk := kit.Ctx{Verb: "talk"}
	node := func(id string, opts ...Option) Node { return Node{ID: id, Text: "hi", Options: opts} }
	cases := []struct {
		want  string
		nodes []Node
	}{
		{`node 0: ID "" must be a word`, []Node{{}}},
		{`node 0: ID "Hello There"`, []Node{node("Hello There")}},
		{`node 0: duplicate ID "a"`, []Node{node("a"), node("b"), node("a")}},
		{"more than 5 options", []Node{node("a", Option{Key: "1"}, Option{Key: "2"}, Option{Key: "3"}, Option{Key: "4"}, Option{Key: "5"}, Option{Key: "6"})}},
		{`option key "" must be a word`, []Node{node("a", Option{})}},
		{`duplicate option key "1"`, []Node{node("a", Option{Key: "1"}, Option{Key: "1"})}},
		{`leads to unknown node "nowhere"`, []Node{node("a", Option{Key: "1", Next: "nowhere"})}},
		{`item kind "Map"`, []Node{node("a", Option{Key: "1", Grant: kit.Grant{Kind: "Map"}})}},
		{`bad option flag "Met Warden"`, []Node{node("a", Option{Key: "1", Flag: "Met Warden"})}},
		{`bad option flag "k=a`, []Node{node("a", Option{Key: "1", Flag: "k=a\nb"})}},
		{`option flag "talk-x" is reserved for conversations`, []Node{node("a", Option{Key: "1", Flag: "talk-x=a"})}},
		{`option flag "talk-cook" is reserved for conversations`, []Node{node("a", Option{Key: "1", Flag: "talk-cook"})}},
		{`option flag "talk" is reserved for conversations`, []Node{node("a", Option{Key: "1", Flag: "talk="})}},
	}
	for _, c := range cases {
		panics(t, c.want, func() { Dialogue{NPC: "x", Nodes: c.nodes}.Handle(talk) })
	}

	// A mistake in a later node surfaces when a player reaches it.
	d := Dialogue{NPC: "x", Nodes: []Node{node("a", Option{Key: "1", Next: "b"}), node("b", Option{Key: "Two"})}}
	s := newSim(t, d)
	s.say(alice, "talk")
	panics(t, `node 1: option key "Two" must be a word`, func() { s.do(alice, "choose 1") })
}
