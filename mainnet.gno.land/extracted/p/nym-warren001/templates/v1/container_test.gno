package templates

import (
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

var treasure = []kit.Grant{
	{Kind: "coin", Name: "gold coin", Note: "Heavy for its size."},
	{Kind: "gem", Name: "ruby"},
}

func TestContainerLootOnce(t *testing.T) {
	chest := Container{Prop: "chest", Contents: treasure}
	s := newSim(t, chest)

	r, _ := s.do(alice, "open chest")
	expect(t, r.Lines[0], "You open the chest.")
	expect(t, r.Lines[1], "You take the gold coin and the ruby.")
	if len(r.Grants) != 2 || r.Grants[0] != treasure[0] || r.Grants[1].Name != "ruby" {
		t.Fatalf("grants %+v", r.Grants)
	}
	if s.flag(alice, "loot-chest") != "done" || chest.FlagKey() != "loot-chest" || !chest.Looted(s.ctx(alice, "look")) {
		t.Fatalf("flags %v", s.flags[alice])
	}
	if s.state("chest") != "open" {
		t.Fatal("the chest prop should show open")
	}

	// Once per player, by every verb.
	for _, line := range []string{"open chest", "search chest", "take coin from chest", "take sword from chest"} {
		r, _ := s.do(alice, line)
		if len(r.Grants) != 0 || r.Lines[0] != "The chest is empty." {
			t.Fatalf("%q after looting: %+v", line, r)
		}
	}

	// Bob loots his own; the prop is already open, so the scene is untouched.
	r, _ = s.do(bob, "search chest")
	if len(r.Grants) != 2 || len(r.Scene) != 0 {
		t.Fatalf("bob: %+v", r)
	}
}

func TestContainerTakeFrom(t *testing.T) {
	chest := Container{Noun: "old box", Contents: treasure, Opened: "The lid groans.", Empty: "Only dust."}
	s := newSim(t, chest)
	expect(t, s.say(alice, "take sword from box"), "There is no sword in the old box.")
	if len(s.flags[alice]) != 0 {
		t.Fatal("asking for something absent must not loot")
	}
	r, _ := s.do(alice, "take coin from old box")
	if len(r.Grants) != 2 || r.Lines[0] != "The lid groans." || len(r.Scene) != 0 {
		t.Fatalf("take coin: %+v", r)
	}
	expect(t, s.say(alice, "open box"), "Only dust.")
	for _, line := range []string{"take all from box", "take everything from box", "take from box", "take ruby from box"} {
		r, _ := newSim(t, chest).do(bob, line)
		if len(r.Grants) != 2 {
			t.Fatalf("%q: %+v", line, r)
		}
	}
}

func TestContainerKey(t *testing.T) {
	chest := Container{Prop: "chest", Contents: treasure[:1], Key: "key", Issuer: forgePath}
	s := newSim(t, chest)
	expect(t, s.say(alice, "open chest"), "The chest is locked.")
	s.mint(alice, fakePath, "key", "brass key")
	expect(t, s.say(alice, "open chest"), "Your brass key doesn't fit the chest.")
	expect(t, s.say(alice, "take coin from chest"), "Your brass key doesn't fit")
	key := s.mint(alice, forgePath, "key", "iron key")
	r, _ := s.do(alice, "unlock chest")
	expect(t, r.Lines[0], "You unlock the chest with your iron key.")
	expect(t, r.Lines[1], "You take the gold coin.")
	if len(r.Lines) != 2 || len(r.Takes) != 0 || !s.holds(alice, key.Serial) {
		t.Fatalf("the key opens but stays: %+v", r)
	}
	expect(t, s.say(bob, "open chest"), "The chest is locked.")
}

func TestContainerWithNothingInside(t *testing.T) {
	s := newSim(t, Container{Noun: "barrel"}) // no Prop: a barrel sprite has no "open" state
	r, _ := s.do(alice, "open barrel")
	expect(t, r.Lines[0], "You open the barrel.")
	expect(t, r.Lines[1], "The barrel is empty.")
	if len(r.Flags)+len(r.Scene) != 0 {
		t.Fatal("an empty container stores nothing")
	}
	expect(t, s.say(alice, "search barrel"), "You open the barrel.") // and again, still free

	s = newSim(t, Container{Prop: "chest"})
	s.say(alice, "open chest")
	if s.state("chest") != "open" || len(s.flags[alice]) != 0 {
		t.Fatal("an empty chest still shows open")
	}
}

func TestContainerIgnores(t *testing.T) {
	s := newSim(t, Container{Prop: "chest", Contents: treasure})
	for _, line := range []string{
		"look", "open", "open door", "search room", "take coin", "take chest",
		"take coin from box", "close chest", "kick chest", "go chest",
	} {
		s.pass(alice, line)
	}
}

func TestContainerConfig(t *testing.T) {
	c := kit.Ctx{Verb: "open", Args: []string{"chest"}}
	four := append(append([]kit.Grant{}, treasure...), treasure...)
	panics(t, "at most 3 Contents", func() { Container{Contents: four}.Handle(c) })
	panics(t, `item kind "Gold Coin"`, func() { Container{Contents: []kit.Grant{{Kind: "Gold Coin"}}}.Handle(c) })
	panics(t, "Prop must be a scene prop", func() { Container{Prop: "treasure-chest!"}.Handle(kit.Ctx{Verb: "open", Args: []string{"chest"}}) })
	panics(t, "Key must be an item kind", func() { Container{Key: "Key"}.Handle(c) })
}
