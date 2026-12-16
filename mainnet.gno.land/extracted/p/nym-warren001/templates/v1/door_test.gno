package templates

import (
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

func TestDoorPerPlayer(t *testing.T) {
	door := Door{Exit: "north", Prop: "door", Key: "key", Issuer: forgePath}
	s := newSim(t, chain{door, walker{}}, "north", "east")

	expect(t, s.say(alice, "go north"), "The door is locked.")
	expect(t, s.say(alice, "unlock door"), "The door is locked.")

	// A key of the right kind from the wrong room does not fit.
	s.mint(alice, fakePath, "key", "brass key")
	expect(t, s.say(alice, "unlock door with brass key"), "Your brass key doesn't fit the door.")
	expect(t, s.say(alice, "go north"), "The door is locked.")

	// The genuine key does, whether named or merely held; it is not consumed.
	key := s.mint(alice, forgePath, "key", "iron key")
	r, _ := s.do(alice, "open door")
	expect(t, r.Lines[0], "You unlock the door with your iron key.")
	if len(r.Takes) != 0 || !s.holds(alice, key.Serial) {
		t.Fatal("a door without Consume must not take the key")
	}
	if s.flag(alice, "door-north") != "open" || door.FlagKey() != "door-north" || len(r.Scene) != 0 {
		t.Fatalf("per-player door state: flags %v scene %v", s.flags[alice], r.Scene)
	}
	expect(t, s.say(alice, "unlock north door"), "The door is already open.")
	if r, _ := s.do(alice, "go north"); r.Move != "north" || len(r.Lines) != 0 {
		t.Fatalf("go north when open: %+v", r)
	}
	if r, _ := s.do(alice, "go east"); r.Move != "east" {
		t.Fatal("Walk still serves ungated exits")
	}

	// Bob has his own door.
	expect(t, s.say(bob, "go north"), "The door is locked.")
	s.mint(bob, forgePath, "key", "iron key")
	expect(t, s.say(bob, "unlock door"), "You unlock")
	if r, _ := s.do(bob, "go north"); r.Move != "north" {
		t.Fatal("bob after unlocking")
	}
}

func TestDoorConsume(t *testing.T) {
	door := Door{Exit: "down", Prop: "trapdoor", Key: "key", Issuer: forgePath, Consume: true}
	s := newSim(t, door, "down")
	key := s.mint(alice, forgePath, "key", "brass key")
	s.mint(alice, forgePath, "lens", "brass lens")

	// The world lets a room take only an item the command named.
	expect(t, s.say(alice, "unlock trapdoor"), "Unlock the trapdoor with what?")
	expect(t, s.say(alice, "open door"), "Open the trapdoor with what?")
	if !s.holds(alice, key.Serial) {
		t.Fatal("key taken without being named")
	}
	r, _ := s.do(alice, "unlock trapdoor with brass key")
	if len(r.Takes) != 1 || r.Takes[0] != key.Serial {
		t.Fatalf("Takes = %v, want exactly [%d]", r.Takes, key.Serial)
	}
	if s.holds(alice, key.Serial) || len(s.held[alice]) != 1 {
		t.Fatal("the key must be burnt and nothing else")
	}
	if r, _ := s.do(alice, "go down"); r.Move != "down" {
		t.Fatal("go down after unlocking")
	}

	// A named fake is refused even when the real key is held but not named,
	// and naming the real one burns exactly that one.
	iron := s.mint(bob, forgePath, "key", "iron key")
	fake := s.mint(bob, fakePath, "key", "brass key")
	expect(t, s.say(bob, "unlock trapdoor with brass key"), "Your brass key doesn't fit the trapdoor.")
	if r, _ := s.do(bob, "unlock trapdoor with iron key"); len(r.Takes) != 1 || r.Takes[0] != iron.Serial {
		t.Fatalf("bob's iron key: Takes = %v", r.Takes)
	}
	if !s.holds(bob, fake.Serial) || s.holds(bob, iron.Serial) {
		t.Fatal("only the iron key may burn")
	}
}

func TestDoorShared(t *testing.T) {
	door := Door{Exit: "north", Prop: "gate", Key: "key", Shared: true, Unlocked: "The gate swings wide."}
	s := newSim(t, door, "north")
	s.mint(alice, fakePath, "key", "bent key") // no Issuer: any room's key fits

	expect(t, s.say(bob, "go north"), "The gate is locked.")
	r, _ := s.do(alice, "unlock gate")
	expect(t, r.Lines[0], "The gate swings wide.")
	if len(r.Flags) != 0 || s.state("gate") != "open" {
		t.Fatalf("a Shared door lives in the scene: %+v", r)
	}
	// Bob never had a key, but the gate is open for everyone now.
	if r, _ := s.do(bob, "go north"); r.Move != "north" {
		t.Fatal("bob through the shared gate")
	}
	expect(t, s.say(bob, "open gate"), "The gate is already open.")
}

func TestDoorWithoutKey(t *testing.T) {
	door := Door{Exit: "west", Opened: "It's open, go on."}
	s := newSim(t, door, "west")
	expect(t, s.say(alice, "go west"), "The door is closed.")
	expect(t, s.say(alice, "open door"), "You open the door.")
	expect(t, s.say(alice, "open door"), "It's open, go on.")
	if r, _ := s.do(alice, "go west"); r.Move != "west" {
		t.Fatal("go west")
	}
}

func TestDoorExitNotDug(t *testing.T) {
	// The author gates an exit the room does not have (yet): the door opens,
	// but there is nowhere to go, and the reply must not Move.
	s := newSim(t, Door{Exit: "north"}, "south")
	s.say(alice, "open door")
	r, _ := s.do(alice, "go north")
	if r.Move != "" {
		t.Fatal("moved through a missing exit")
	}
	expect(t, r.Lines[0], "You can't go that way.")
}

func TestDoorIgnores(t *testing.T) {
	north := Door{Exit: "north", Prop: "door", Key: "key"}
	s := newSim(t, north, "north", "east")
	for _, line := range []string{
		"look", "take key", "examine door", "pull lever",
		"go east", "go", "go through north", // other exits, nowhere, not the first word
		"unlock chest", "open window", "unlock",
		"unlock east door", // names another exit of the room
		"knock door",
	} {
		s.pass(alice, line)
	}

	// Two doors: "east door" reaches the east one even with north first.
	east := Door{Exit: "east", Prop: "gate", Unlocked: "The east gate creaks."}
	s = newSim(t, chain{north, east}, "north", "east")
	expect(t, s.say(alice, "open east door"), "The east gate creaks.")
	expect(t, s.say(alice, "open gate"), "already open")

	// A Door on "in" hears the preposition too; templates before it come
	// first, as its documentation advises.
	in := Door{Exit: "in"}
	s = newSim(t, chain{Container{Prop: "chest", Contents: treasure}, in}, "in")
	expect(t, s.say(alice, "open chest in corner"), "You take the gold coin")
	expect(t, s.say(alice, "open door"), "You open the door.")
}

func TestDoorConfig(t *testing.T) {
	c := kit.Ctx{Verb: "open", Args: []string{"door"}}
	panics(t, "Exit must be an exit name", func() { Door{}.Handle(c) })
	panics(t, "needs a scene Prop", func() { Door{Exit: "north", Shared: true}.Handle(c) })
	panics(t, "Key must be an item kind", func() { Door{Exit: "north", Key: "Brass Key"}.Handle(c) })
	// Unrelated commands never reach the check.
	if _, ok := (Door{}).Handle(kit.Ctx{Verb: "look"}); ok {
		t.Fatal("handled look")
	}
}

func TestItemGate(t *testing.T) {
	gate := ItemGate{Exit: "up", Issuer: forgePath, Kind: "lens"}
	s := newSim(t, chain{gate, walker{}}, "up", "south")

	expect(t, s.say(alice, "go up"), "You need a lens to pass.")
	s.mint(alice, fakePath, "lens", "brass lens")
	expect(t, s.say(alice, "go up"), "Your brass lens doesn't work here: it was made in the wrong room.")
	lens := s.mint(alice, forgePath, "lens", "brass lens")
	r, _ := s.do(alice, "go up")
	if r.Move != "up" || len(r.Takes) != 0 || !s.holds(alice, lens.Serial) {
		t.Fatalf("a pass is shown, not consumed: %+v", r)
	}
	if r, _ := s.do(alice, "go up"); r.Move != "up" {
		t.Fatal("a pass works every time")
	}
	if r, _ := s.do(alice, "go south"); r.Move != "south" {
		t.Fatal("other exits are Walk's")
	}

	// Bob has no pass; alice's does not help him.
	expect(t, s.say(bob, "go up"), "You need a lens")
	if !gate.Allows(s.ctx(alice, "go up")) || gate.Allows(s.ctx(bob, "go up")) {
		t.Fatal("Allows")
	}

	for _, line := range []string{"look", "go", "go down", "climb up", "take lens", "use lens"} {
		newSim(t, gate, "up").pass(alice, line)
	}
}

func TestItemGateOptions(t *testing.T) {
	s := newSim(t, ItemGate{Exit: "out", Issuer: forgePath, Refuse: "The guard shakes her head."}, "out")
	expect(t, s.say(alice, "go out"), "The guard shakes her head.")
	s.mint(alice, forgePath, "badge", "forge badge") // Kind "" accepts any item from Issuer
	if r, _ := s.do(alice, "go out"); r.Move != "out" {
		t.Fatal("any item from the issuer")
	}
	expect(t, newSim(t, ItemGate{Exit: "out", Issuer: forgePath}, "out").say(bob, "go out"), "You may not pass.")
	expect(t, newSim(t, ItemGate{Exit: "out", Kind: "orb"}, "out").say(bob, "go out"), "You need an orb to pass.")

	// A gate on an exit the room lacks never moves anyone.
	s = newSim(t, ItemGate{Exit: "up", Kind: "lens"}, "down")
	s.mint(alice, forgePath, "lens", "lens")
	expect(t, s.say(alice, "go up"), "You can't go that way.")

	panics(t, "Kind must be an item kind", func() {
		ItemGate{Exit: "up", Kind: "Lens!"}.Handle(kit.Ctx{Verb: "go", Args: []string{"up"}})
	})
}

// TestGatesFailClosed: a gate whose exit can never match what the grammar
// delivers ("North" for north, or none at all) must not stay silent while
// Walk lets everyone through. It panics on any move, so the room's first
// transcript test finds it.
func TestGatesFailClosed(t *testing.T) {
	for _, line := range []string{"go north", "go up", "go"} {
		c := newSim(t, walker{}, "north", "up").ctx(alice, line)
		panics(t, `Door "North": Exit must be an exit name`, func() { Door{Exit: "North", Key: "key"}.Handle(c) })
		panics(t, `Door "": Exit must be an exit name`, func() { Door{Key: "key"}.Handle(c) })
		panics(t, `ItemGate "Up": Exit must be an exit name`, func() { ItemGate{Exit: "Up", Kind: "lens"}.Handle(c) })
		panics(t, `ItemGate "": Exit must be an exit name`, func() { ItemGate{Kind: "lens"}.Handle(c) })
		panics(t, "Move must be an exit name", func() { Lock{Move: "Up"}.Handle(c) })
		// An abbreviation would never match: the grammar delivers "north"
		// for "go n", and Walk would let everyone through.
		for _, short := range []string{"n", "s", "e", "w", "ne", "nw", "se", "sw", "u", "d"} {
			panics(t, `Door "`+short+`": Exit must be an exit name, spelled as the world spells it (north, not n)`, func() { Door{Exit: short, Key: "key"}.Handle(c) })
			panics(t, `ItemGate "`+short+`": Exit must be an exit name`, func() { ItemGate{Exit: short, Kind: "lens"}.Handle(c) })
			panics(t, "Move must be an exit name", func() { Lock{Move: short}.Handle(c) })
		}
	}
	// Commands that are not moves still never reach the checks.
	for _, h := range []handler{Door{Exit: "North"}, ItemGate{}, Lock{Move: "Up"}} {
		newSim(t, h, "north").pass(alice, "look")
	}
}
