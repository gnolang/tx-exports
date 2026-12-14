// The commons played against the real world, laid out as the launch lays it
// out: north of the Threshold, and the spawn, so that newcomers arrive here
// and home leads here. The test is a package of its own (commons_test), not
// the room's: only the world's admin may dig the Threshold's exits and set
// the spawn, and a test function in the room's own package runs as the
// room's realm (warden_test.gno tests the room's parts there).
package commons_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/rooms/commons/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// owner owns the room under gno test, which loads packages without a
	// signer (commons.gno, owner).
	owner = "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"
	path  = "gno.land/r/nym-warren001/rooms/commons/v1"
)

// The transcript: two newcomers arrive beside the Warden, talk to him at
// once, read the board, try the fountain and a few wrong things, and hear
// what the room says when the other wishes.
const transcript = `
# The admin dug the way in from the Threshold and made the commons the
# spawn (TestTranscript); the room's owner digs the way back.
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig commons south threshold

# A newcomer arrives here, and the room says where they are and what to do.
alice> @join alice
  Welcome to the Warren, alice!
  == The Commons ==
  where every traveller to the Warren first arrives.
  talk to warden.
  South is the Threshold, the crossroads of the Warren.
  Exits: south
alice> help
  This room: talk, choose, read, drink, wish.

# The Warden. A conversation is the player's own: a flag of theirs holds
# where they are in it.
alice> choose 1
  You are not talking to anyone. Try: talk to warden.
alice> talk to the fountain
  Nobody else here is much of a talker.
alice> tlak to warden
  "tlak" is not a command here. Did you mean talk?
alice> talk to warden
  The Warden looks up from a ledger thick with names.
  "Welcome to the Warren! This is the commons, where every traveller first arrives.
  South is the Threshold, the crossroads, and past it the Star Chart waits.
  [1] How do I get around?
  [2] Tell me about the Star Chart.
  [5] Goodbye.
  (choose 1, 2, 3, 4 or 5)
alice> choose 9
  Choose 1, 2, 3, 4 or 5.
alice> choose 1
  You: How do I get around?
  home brings you back here from anywhere
alice> choose 2
  You: Something else.
alice> choose 2
  You: Tell me about the Star Chart.
  past the Threshold, just south of here
  the library to its east
  [1] Where do I start?
  [4] I am at the telescope.
# Hints are graduated: a nudge first, the plain steps on asking again.
alice> choose 1
  You: Where do I start?
  Go south to the Threshold, then east into the library
  [1] I am still stuck.
alice> choose 1
  You: I am still stuck.
  answer and your word
  silver feather
  read atlas
  [1] Back to the Star Chart.

# bob arrives mid-conversation, beside alice. His talk starts at the
# beginning; alice's stays where she left it.
bob> @join bob
  == The Commons ==
  Here: alice.
bob> choose 3
  You are not talking to anyone.
bob> talk
  Ask me anything.
bob> choose 3
  You: How do I build a room of my own?
  world.RegisterRoom
  [2] How do I put it in the world?
bob> choose 1
  kittest transcript
  gno test
bob> choose 1
  You: And then?
  gnokey addpkg
  the stewards have read it and listed it
  portal hall, south of the Threshold
  world.Dig
alice> choose 1
  You: Back to the Star Chart.
  [2] I have a silver feather.
alice> choose 2
  You: I have a silver feather.
  west of the Threshold
alice> choose 1
  pull lever
  pull it again
  assemble lens
  a feather from any other room will not do
alice> choose 1
alice> choose 3
  up from the library
  brass lens
alice> choose 1
  climb up (u)
  read atlas
alice> choose 1
alice> choose 4
  four digits
alice> choose 1
  read atlas
  dial 1234 on telescope
  star chart
# Thank you ends the conversation. A bare number is a choice too.
alice> choose 2
  You: Thank you.
  The Warden nods.
alice> choose 1
  You are not talking to anyone.
alice> 1
  You are not talking to anyone.
# Every talk starts again from the greeting.
alice> talk to warden
  The Warden looks up from a ledger thick with names.
  (choose 1, 2, 3, 4 or 5)
alice> 5
  You: Goodbye.
  The Warden nods.
bob> choose 2
  You: Something else.
  Ask me anything.
bob> choose 4
  You: Is it safe to walk into strangers' rooms?
  the world runs that stranger's code with the room's own authority and nothing more
bob> choose 1
  checks every answer against its own records
  -max-deposit
bob> choose 1
bob> choose 3
  You: How do I build a room of my own?
bob> choose 3
  You: Where can I see one?
  @source
  a room telling everyone in it what just happened.
bob> choose 2
  You: Thank you.

# The noticeboard, the fountain, the soup, and what the room does not know.
alice> read
  Notes crowd the noticeboard
  WELCOME, TRAVELLER. This is the commons, where everyone arrives; home brings you back.
  LOST: one star chart.
  ROOMS WANTED.
  THE CODE IS OPEN.
  the fountain grants wishes. probably.
alice> read the notices
  ROOMS WANTED.
alice> x noticeboard
  LOST: one star chart.
alice> read book
  You can't read that here.
alice> drink from the fountain
  The water is cold
alice> drink ale
  You can't drink that here.
alice> eat soup
  it is mostly leeks, and it is exactly what you needed.
alice> take coins
  Wishes are not refundable.
alice> take ledger
  You don't see that here.
alice> look at the fountain
  A stone rabbit leans over the water
alice> x warden
  an old rabbit with a white beard
  Talk to warden to ask a question.
alice> x clock
  Its hands point to block
alice> x map
  new rooms pencilled in at the edges as builders dig them. North is at the top.
alice> x pot
  of something nobody has ever named.
alice> x tables
  where travellers trade news between rooms.
alice> x banner
  You see nothing special.
alice> dance
  "dance" is not a command here. Type help to see what you can do.

# A wish is heard by everyone else in the room, in the room's voice, at
# their next command; what is said, too.
alice> wish
  a wish
bob> look
  » alice tosses a coin into the fountain and makes a wish. The stone rabbit pretends not to listen.
  == The Commons ==
alice> 'Thank you, Warden.
  You say: Thank you, Warden.
bob> look
  alice says: Thank you, Warden.
  == The Commons ==
bob> @source
  This room is gno.land/r/nym-warren001/rooms/commons/v1

# Out to the crossroads and home again: home leads to the spawn.
bob> s
  == The Threshold ==
  Exits: north
bob> home
  == The Commons ==
  Here: alice.
bob> home
  == The Commons ==
`

func TestTranscript(cur realm, t *testing.T) {
	// The admin owns the Threshold and governs the world until a policy
	// does. Under gno test the admin is the empty address, which a test can
	// act as only before its first SetRealm. This is the launch's order:
	// dig the commons in, then make it the spawn.
	world.Dig(cross(cur), "threshold", "north", "commons", "")
	world.SetSpawn(cross(cur), "commons")
	for _, s := range kittest.Parse(transcript) {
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
}

// A wish is the room's to tell: the wisher hears their wish, never the
// room's line about it, while everyone else in the room hears that line,
// and only once. (testing.SetRealm sets the realm of the frame that calls
// it, so each step sets it here rather than in a helper.)
func TestWishEcho(cur realm, t *testing.T) {
	alice, bob := kittest.Addr("alice"), kittest.Addr("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	world.Do(cross(cur), "look") // bob has heard everything so far
	testing.SetRealm(testing.NewUserRealm(alice))
	if out := world.Do(cross(cur), "wish"); strings.Contains(out, "»") {
		t.Errorf("the wisher heard the room's line:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if out := world.Do(cross(cur), "look"); strings.Contains(out, "»") {
		t.Errorf("the wisher heard the room's line after the wish:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	out := world.Do(cross(cur), "look")
	if strings.Count(out, "» alice tosses a coin into the fountain") != 1 || !strings.HasPrefix(out, "»") {
		t.Errorf("bob did not hear the wish first, once:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if out := world.Do(cross(cur), "look"); strings.Contains(out, "»") {
		t.Errorf("bob heard the wish twice:\n%s", out)
	}
}

// After the transcript: the commons is the spawn, it belongs to testOwner,
// it is listed (gno test's world lists every room at once), and playing it
// wrote nothing but flags and the room's log: no solves, no items, and the
// wishes are echoes in the log, under no player's name.
func TestRecord(t *testing.T) {
	if w := world.WorldJSON(); !strings.Contains(w, `"spawn":"`+path+`"`) {
		t.Errorf("the commons is not the spawn: %s", w)
	}
	r := world.RoomJSON("commons")
	for _, want := range []string{
		`"owner":"` + owner + `"`, `"listed":true`, `"solves":0`, `"handler":true`, `"describe":false`,
		`"name":"","kind":"echo","text":"alice tosses a coin into the fountain and makes a wish.`,
	} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON lacks %s: %s", want, r)
		}
	}
	if p := world.PlayerJSON("alice"); !strings.Contains(p, `"inventory":[]`) {
		t.Errorf("alice was given something: %s", p)
	}
}
