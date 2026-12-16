package templates

import (
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

// TestEveryReplyValid drives every template, alone and all together in one
// room, through a battery of commands from players holding nothing, genuine
// items, or look-alikes. sim.do fails the test on any reply kit.Validate
// rejects, on any non-empty reply to an unhandled command, and on more than
// kit.MaxFlags flags.
func TestEveryReplyValid(t *testing.T) {
	templates := []handler{
		walker{},
		Door{Exit: "north", Prop: "door", Key: "key", Issuer: forgePath},
		Door{Exit: "down", Prop: "trapdoor", Key: "key", Consume: true},
		Door{Exit: "north", Prop: "door", Key: "key", Shared: true, Consume: true},
		Door{Exit: "vault"}, // an exit the room does not have
		ItemGate{Exit: "up", Issuer: forgePath, Kind: "lens"},
		ItemGate{Exit: "out"},
		Container{Prop: "chest", Contents: treasure},
		Container{Prop: "chest", Contents: treasure, Key: "key", Issuer: forgePath},
		Container{Noun: "barrel"},
		lectern,
		Riddle{Answers: []string{"time"}},
		warden,
		Dialogue{},
		Lock{Noun: "telescope", Reward: kit.Grant{Kind: "chart"}, Move: "up", Solves: true},
		Lock{Digits: 8, Move: "vault"},
	}
	all := chain{lectern, warden, templates[1], templates[5], templates[7], templates[14], walker{}}
	templates = append(templates, all)

	commands := []string{
		"look", "go", "go north", "go up", "go down", "go vault", "go out", "go west",
		"open", "open door", "unlock door", "unlock north door with key", "unlock trapdoor with brass key",
		"open trapdoor with iron key", "open chest", "search chest", "unlock chest",
		"take all from chest", "take ruby from chest", "take sword from chest", "take key", "open barrel",
		"read", "read lectern", "examine book", "answer", "answer the sun", "answer your shadow", "answer time",
		"talk", "talk to warden", "choose 1", "choose 2", "choose 3", "choose 9", "choose 1", "choose 2",
		"dial", "dial 1234", "dial " + Code(roomPath, alice, 4) + " on telescope",
		"enter " + Code(roomPath, alice, 8), "enter portal", "dial 12345678901234567890",
		"go up", "go north", "go vault", "talk", "choose 3", "xyzzy",
	}
	for i, h := range templates {
		s := newSim(t, h, "north", "down", "up", "out")
		s.mint(bob, forgePath, "key", "iron key")
		s.mint(bob, forgePath, "lens", "brass lens")
		s.mint(carol, fakePath, "key", "brass key")
		s.mint(carol, fakePath, "lens", "brass lens")
		for round := 0; round < 2; round++ {
			for _, actor := range []address{alice, bob, carol} {
				for _, line := range commands {
					s.do(actor, line)
				}
			}
		}
		if i == len(templates)-1 && (!s.solved[alice] || s.flag(alice, "riddle-lectern") == "") {
			t.Fatalf("the combined room should have been solved: %v", s.flags[alice])
		}
	}
}
