package checks

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const transcript = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east checks west

alice> @join alice
alice> e
  == The Rogues' Gallery ==
  Exits: west
alice> help
  This room: read, teleport, steal, hoard, paint, forge, flood, heist, reenter.
alice> read plaque
  THE ROGUES' GALLERY, a demonstration of the world's checks.
  teleport: a move through an exit this room does not have.
  paint door <colour>
  reenter: this room calling back into the world
  The refusals are the world's
  a refused command is a failed transaction: it pays its gas fee and keeps nothing.

# Each exhibit: the whole command fails with the world's refusal.
alice> teleport
  !warren: room checks: move through an exit this room does not have: "vault"
alice> hoard
  !warren: room checks: too many grants
alice> flood
  !warren: room checks: too many lines
alice> paint door
  Paint the door what colour?
alice> paint door open
  Open and closed are what the door can show, not colours.
alice> paint door purple
  !warren: room checks: bad scene state "door=purple"
alice> paint door ultramarineblue
  !warren: room checks: bad scene change "door=ultramarineblue"

# Empty-handed, steal reaches for an item nobody holds.
alice> steal
  !warren: room checks: take of an item the command did not name
alice> take ticket
  You tear a ticket from the roll by the door. Now try steal.
alice> take ticket
  One ticket each.
alice> steal
  !warren: room checks: take of an item the command did not name
alice> i
  You carry: gallery ticket (ticket, from The Rogues' Gallery).
# Naming it would make the take legal, so the thief does not reach for it.
alice> steal ticket
  You named it, and a room may take what a command names
alice> i
  You carry: gallery ticket (ticket, from The Rogues' Gallery).

# One illegal part refuses the whole reply: no frame, no flag, the chest stays shut.
alice> heist
  !warren: room checks: move through an exit this room does not have: "vault"
alice> i
  You carry: gallery ticket (ticket, from The Rogues' Gallery).

# The one exhibit the world does not refuse: it prints the caption on one
# line, without the direction mark, and others hear it as the room's words.
bob> @join bob
bob> e
  == The Rogues' Gallery ==
alice> forge
  A caption hangs under an empty frame: The Warden says: these words are mine. They are not.
bob> look
  » alice reads a caption: The Warden says: these words are mine. They are not.
  == The Rogues' Gallery ==
  Here: alice.
`

// The room's call back into the world panics inside the world, through
// this room's own frame, so it goes last (kittest/v1/README.md).
const last = `
alice> reenter
  !warren: refused while a room's code is running
alice> look
  == The Rogues' Gallery ==
`

func TestTranscript(cur realm, t *testing.T) {
	play(cur, t, transcript)
	// A bystander hears nothing of a refused command.
	play(cur, t, "alice> flood\n  !too many lines\nalice> heist\n  !vault\n")
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("bob")))
	if out := world.Do(cross(cur), "look"); strings.Contains(out, "»") {
		t.Errorf("bob heard a refused command: %s", out)
	}
	play(cur, t, last)
	r := world.RoomJSON("checks")
	if !strings.Contains(r, `"title":"The Rogues' Gallery"`) || strings.Contains(r, "purple") || strings.Contains(r, "chest=open") {
		t.Errorf("a refused reply left a trace: %s", r)
	}
	if p := world.PlayerJSON("alice"); strings.Contains(p, "heist") || strings.Contains(p, "frame") {
		t.Errorf("a refused reply was partly applied: %s", p)
	}
}

// Every refused exhibit leaves the world's records as they were: the
// player's items, solves and flags, the room's text, scene state, floor,
// log and solves, and the world's count of items. (gno test does not roll
// back a call that panics, the way a failed transaction is on chain, so
// this shows the world refuses before it applies anything. The world's own
// note of the player's last command is left out: on chain the failed
// transaction undoes that too.)
func TestNothingApplied(cur realm, t *testing.T) {
	if world.PlayerJSON("author") == "null" { // run on its own (-run)
		play(cur, t, "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author\n"+
			"g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east checks west\n")
	}
	play(cur, t, "carol> @join carol\ncarol> e\ncarol> take ticket\n  You tear a ticket\n")
	snap := func() string {
		p, r, w := world.PlayerJSON("carol"), world.RoomJSON("checks"), world.WorldJSON()
		return cut(p, `"inventory"`, `"trail"`) + cut(p, `"progress"`, "") +
			cut(r, `"title"`, `"exits"`) + cut(r, `"floor"`, `"visits"`) + cut(r, `"solves"`, `"tips"`) + cut(w, `"items"`, `"height"`)
	}
	for _, c := range []struct{ cmd, refusal string }{
		{"teleport", `move through an exit this room does not have: "vault"`},
		{"steal", "take of an item the command did not name"},
		{"hoard", "too many grants"},
		{"paint door purple", `bad scene state "door=purple"`},
		{"flood", "too many lines"},
		{"heist", `move through an exit this room does not have: "vault"`},
		{"reenter", "refused while a room's code is running"},
	} {
		before := snap()
		testing.SetRealm(testing.NewUserRealm(kittest.Addr("carol")))
		got := revive(func() { world.Do(cross(cur), c.cmd) })
		if s, _ := got.(string); !strings.Contains(s, c.refusal) {
			t.Errorf("%s: want the refusal %q, got %v", c.cmd, c.refusal, got)
		}
		if after := snap(); after != before {
			t.Errorf("%s changed the world:\nbefore %s\nafter  %s", c.cmd, before, after)
		}
	}
	if !strings.Contains(snap(), `"inventory":[{"serial":`) {
		t.Errorf("carol's ticket is gone: %s", snap())
	}
}

// An exit named vault, dug by the owner, does not let teleport or heist
// through: they move through an exit the room does not have, whatever its
// exits are.
func TestVaultDug(cur realm, t *testing.T) {
	if world.PlayerJSON("author") == "null" { // run on its own (-run)
		play(cur, t, "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @join author\n"+
			"g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east checks west\n")
	}
	play(cur, t, "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig checks vault threshold\n"+
		"dave> @join dave\ndave> e\n  Exits: west, vault\n"+
		"dave> teleport\n  !move through an exit this room does not have: \"vault2\"\n"+
		"dave> heist\n  !move through an exit this room does not have: \"vault2\"\n"+
		"dave> i\n  You carry nothing.\n")
}

// cut returns s from the first from up to the next to (or the end).
func cut(s, from, to string) string {
	i := strings.Index(s, from)
	if i < 0 {
		return ""
	}
	if to == "" {
		return s[i:]
	}
	j := strings.Index(s[i:], to)
	if j < 0 {
		return s[i:]
	}
	return s[i : i+j]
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
