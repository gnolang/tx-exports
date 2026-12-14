package bindery

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/archive/v1"
	glassroom "gno.land/r/nym-warren001/rooms/glass/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/lightwell/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
	_ "gno.land/r/outsider/stall1/v1"
)

// The whole Lost Index, both ways in. Under gno test the Threshold gives
// each builder one exit, so the rooms' owner hangs everything off the
// library; on chain the archive is under the library and the Glass Room
// off the portal hall (docs/arc.md). The outsider's stall
// stands for a room another builder deployed outside this namespace.
const layout = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east library west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library north tinker south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library down archive up
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig archive north lightwell south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library south glass out
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig glass north lightwell glass
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig lightwell up bindery down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library east mimic west
outsider> @dig threshold west stall1 east
`

// alice plays the Star Chart and goes down to the Archivist (her three
// answers are given in TestArc, as a player who has looked around would).
const toArchive = `
alice> @join alice
alice> e
alice> answer star
alice> read atlas
alice> n
alice> assemble lens
alice> s
alice> u
alice> dial {bearing} on telescope
  You receive the star chart.
alice> d
alice> d
alice> talk to archivist
  "Question 1 of three:
`

// Through the Archivist's door to the lightwell and up to the bindery.
const toBindery = `
alice> n
  == The Lightwell ==
alice> up
  == The Bindery ==
  A card is pinned to the press.
  Exits: down
alice> help
  This room: bind, read.
alice> read
  BIND YOUR PAGE INTO THE INDEX, AND THE INDEX WILL NAME YOUR MAKERS. (bind page)
alice> read index
  The great book's last pages are missing.
alice> bind page
  You have no page to bind.
alice> d
alice> hold lens in light
  You hold the brass lens in the shaft of starlight.
alice> u
alice> bind page
  and names the realm that made each thing:
  gno.land/r/nym-warren001/rooms/library/v1, gno.land/r/nym-warren001/rooms/tinker/v1, gno.land/r/nym-warren001/rooms/observatory/v1, gno.land/r/nym-warren001/rooms/archive/v1, gno.land/r/nym-warren001/rooms/lightwell/v1.
  The index of makers is yours: 5 realms, every one a package anyone can read.
alice> bind page
  Your page is bound into the index already.
alice> x index
  index of makers — index #
  made by The Bindery (gno.land/r/nym-warren001/rooms/bindery/v1). alice's index names: library, tinker, observatory, archive, lightwell.

# bob reads the glass instead, and carries a token from another builder's
# stall; carol has only the mimic's page.
bob> @join bob
bob> w
bob> take token
  You take a token from the bowl.
bob> e
bob> e
bob> s
bob> whisper {bob}
bob> n
bob> hold shard in light
  You take up the page of starlight.
bob> u
  Earlier here:
  » alice binds a page into the great index, and the book names every realm behind what they carry.
  alice solved The Bindery.
bob> bind
  gno.land/r/outsider/stall1/v1, gno.land/r/nym-warren001/rooms/glass/v1, gno.land/r/nym-warren001/rooms/lightwell/v1.
  The index of makers is yours: 3 realms
bob> x index
  bob's index names: outsider/stall1, glass, lightwell.
bob> read index
  Your page in the index names the realms behind what you carry now:
  gno.land/r/outsider/stall1/v1, gno.land/r/nym-warren001/rooms/glass/v1, gno.land/r/nym-warren001/rooms/lightwell/v1.
carol> @join carol
carol> e
carol> e
carol> buy page
carol> w
carol> s
carol> whisper {carol}
carol> n
carol> u
carol> bind page
  The index will not take your page: it was not written in the lightwell.
`

// notebook is what a player who has looked around the Warren knows: an
// answer to each of the Archivist's twelve questions.
var notebook = []string{"two", "tools stay", "ninety", "cat", "owl", "leeks", "rabbit", "key", "red", "moss", "stone", "book"}

func TestArc(cur realm, t *testing.T) {
	r := strings.NewReplacer(
		"{bearing}", templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", kittest.Addr("alice"), 4),
		"{bob}", words(kittest.Addr("bob")),
		"{carol}", words(kittest.Addr("carol")),
	)
	play(cur, t, r.Replace(layout+toArchive))
	// alice answers from her notebook: a wrong answer costs her nothing
	// but the try.
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("alice")))
	for right := 0; right < 3; {
		before := right
		for _, a := range notebook {
			out := world.Do(cross(cur), "answer "+a)
			if strings.Contains(out, "Just so") || strings.Contains(out, "Three for three") {
				right++
				break
			}
		}
		if right == before {
			t.Fatalf("no answer in the notebook is right after %d", right)
		}
	}
	play(cur, t, r.Replace(toBindery))
	if p := world.PlayerJSON("alice"); !strings.Contains(p, `"solves":6`) {
		t.Errorf("alice has not solved all six rooms of both quests: %s", p)
	}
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

// words is what player whispers to the Glass Room's door: First, and the
// second word worked out by hand from the room's code.
func words(player address) string {
	s := player.String()
	second := ""
	for i := 1; i <= 5; i++ {
		second += s[len(s)-i : len(s)-i+1]
	}
	return glassroom.First(player) + " " + second
}

// A player may carry 24 items from 24 realms with long paths: the bind
// reply must stay within kit.MaxLines, and the index's note within
// kit.MaxItemNote, or the world would refuse the whole command.
func TestLimits(t *testing.T) {
	for _, n := range []int{0, 1, 5, 7, 12, 24} {
		var realms []string
		for i := 0; i < n; i++ {
			realms = append(realms, "gno.land/r/someone-with-a-long-name/a-room-with-a-long-name-"+strconv.Itoa(i)+"/v1")
		}
		lines := listed(realms)
		if len(lines)+2 > kit.MaxLines {
			t.Errorf("%d realms: %d lines", n, len(lines))
		}
		for _, l := range lines {
			if len(l) > kit.MaxLineLen {
				t.Errorf("%d realms: a line of %d bytes", n, len(l))
			}
		}
		for _, name := range []string{"al", "a-sixteen-letter"} {
			s := note(name, realms)
			if len(s) > kit.MaxItemNote || kit.Clean(s, kit.MaxItemNote) != s {
				t.Errorf("%d realms: note %q (%d bytes)", n, s, len(s))
			}
		}
	}
	if got := note("bob", []string{"gno.land/r/nym-warren001/rooms/glass/v1", "gno.land/r/alice/cellar/v2"}); got != "bob's index names: glass, alice/cellar." {
		t.Errorf("note: %q", got)
	}
	if got := listed([]string{"a", "b"}); len(got) != 1 || got[0] != "a, b." {
		t.Errorf("listed: %q", got)
	}
}
