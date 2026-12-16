package glass

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/rooms/lightwell/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// second is the handler's second word, worked out the way a reader of the
// source would: this room's name is "glass", five letters, so it is the
// last five characters of the address, read backwards.
func second(a address) string {
	s := a.String()
	out := ""
	for i := 1; i <= len("glass"); i++ {
		out += s[len(s)-i : len(s)-i+1]
	}
	return out
}

// {alice1} {alice2} and {bob1} {bob2} stand for each player's two words;
// {aliceaddr} for alice's address (TestTranscript).
const transcript = `
# The owner digs the room in (from the portal hall, on chain) and the
# Lightwell behind its glass door.
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold south glass out
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig glass north lightwell glass

alice> @join alice
alice> s
  == The Glass Room ==
  FOR THOSE WHO READ CODE
  type @source.
  Exits: out, north
alice> help
  This room: whisper, read.
alice> n
  The smoked glass door does not move.
alice> open door
  It opens for two whispered words
alice> read
  WHISPER <FIRST> <SECOND>. Both words are yours alone.
  The first, the chain will tell anyone who asks it (vm/qeval).
alice> read book
  It is open at a function called First.
alice> @source
  gno.land/r/nym-warren001/rooms/glass/v1
alice> @whoami
  {aliceaddr}
alice> whisper
  The door wants two words: whisper <first> <second>.
alice> whisper {alice1}
  The door wants two words
alice> whisper {bob1} {alice2}
  Your first word is not the one it waits for.
alice> whisper {alice1} {bob2}
  The glass warms at your first word, then darkens again at the second.
# Upper case is the player's own: the grammar lowers every word.
alice> whisper to the door {alice1} {alice2}
  The smoked glass clears, and the door swings open to the north
  A shard of clear glass comes away in your hand.
alice> whisper {alice1} {alice2}
  The door has cleared for you already.
alice> i
  glass shard (shard, from The Glass Room)
alice> x shard
  Proof that alice read the Glass Room's code.

# bob arrives to hear it, and alice's words are not his.
bob> @join bob
bob> s
  Earlier here:
  alice solved The Glass Room.
bob> whisper {alice1} {alice2}
  The glass
bob> go through door
  The smoked glass door does not move.
bob> whisper {bob1} {bob2}
  you read the room, and the room read you.
bob> go through door
  == The Lightwell ==
alice> n
  == The Lightwell ==
  Here: bob.
alice> go glass
  == The Glass Room ==
alice> out
  == The Threshold ==
`

func TestTranscript(cur realm, t *testing.T) {
	alice, bob := kittest.Addr("alice"), kittest.Addr("bob")
	if First(alice) == First(bob) {
		t.Fatalf("alice and bob share a first word (1 chance in 16): pick other actors")
	}
	t.Logf("alice %s: %s %s; bob %s: %s %s", alice, First(alice), second(alice), bob, First(bob), second(bob))
	script := strings.NewReplacer(
		"{aliceaddr}", alice.String(),
		"{alice1}", strings.ToUpper(First(alice)), "{alice2}", second(alice),
		"{bob1}", First(bob), "{bob2}", second(bob),
	).Replace(transcript)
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
	if r := world.RoomJSON("glass"); !strings.Contains(r, `"solves":2`) || !strings.Contains(r, `"firstSolvers":["alice","bob"]`) {
		t.Errorf("RoomJSON(glass): %s", r)
	}
}

// The words are spread over the players: 200 addresses give many pairs,
// and every first word is one of the sixteen.
func TestSpread(t *testing.T) {
	firsts := map[string]bool{}
	pairs := map[string]bool{}
	for i := 0; i < 200; i++ {
		a := kittest.Addr("p" + string(rune('a'+i%26)) + string(rune('a'+(i/26)%26)))
		firsts[First(a)] = true
		pairs[First(a)+" "+second(a)] = true
	}
	if len(firsts) != 16 {
		t.Errorf("200 addresses gave %d first words of 16", len(firsts))
	}
	if len(pairs) < 195 {
		t.Errorf("200 addresses gave only %d distinct pairs of words", len(pairs))
	}
}

// here must be this realm's own path, or First would hash the wrong one.
func TestHere(cur realm, t *testing.T) {
	if p := cur.PkgPath(); p != here {
		t.Errorf("here is %q, but this realm is %q", here, p)
	}
}
