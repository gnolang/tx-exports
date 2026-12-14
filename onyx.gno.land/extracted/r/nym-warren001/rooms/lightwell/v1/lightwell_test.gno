package lightwell

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	glassroom "gno.land/r/nym-warren001/rooms/glass/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// words is what player whispers to the glass door: First, and the
// handler's second word worked out by hand (the last five characters of
// the address, backwards; see rooms/glass/v1).
func words(player address) string {
	s := player.String()
	second := ""
	for i := 1; i <= 5; i++ {
		second += s[len(s)-i : len(s)-i+1]
	}
	return glassroom.First(player) + " " + second
}

// Under gno test the Threshold gives each builder one exit, so the owner
// hangs the rooms off the library. On chain the Lightwell is behind both
// the Glass Room's door and the Archivist's (see the bindery's test, which
// plays both ways in).
const transcript = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east library west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library north tinker south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library south glass out
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig glass north lightwell glass
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library east mimic west

# alice reads the glass and brings its shard.
alice> @join alice
alice> e
alice> s
alice> whisper {alice}
  A shard of clear glass comes away in your hand.
alice> n
  == The Lightwell ==
  a single shaft of starlight falls straight down onto a reading desk, where a page lies blank.
  Exits: glass
alice> help
  This room: hold, read.
alice> read
  Carved round the edge of the desk: WHAT THE LIGHT CARRIES, GLASS WILL SHOW.
alice> x page
  Whatever the light carries, it does not show by itself.
alice> x starlight
  Starlight is every colour at once; to plain eyes it is only white.
alice> hold hand in light
  The starlight falls white on your hand, and on the page, and shows nothing.
alice> hold lens in light
  You carry nothing like that.
alice> hold shard in starlight
  You hold the glass shard in the shaft of starlight.
  where they fall the blank page fills with writing
  "Gone up to the bindery, to bind the index. Bring a page. The Astronomer, and T."
  You take up the page of starlight.
alice> use shard
  Your page is written already
alice> x page
  page of starlight — page #
  made by The Lightwell (gno.land/r/nym-warren001/rooms/lightwell/v1). Written in starlight for alice at the lightwell.

# bob makes a lens at the tinker's and reads the glass, then gives his
# shard away: a lens splits the light, but the page writes only for a
# reader.
bob> @join bob
bob> e
bob> answer star
bob> n
bob> assemble lens
  You receive the brass lens.
bob> s
bob> s
bob> whisper {bob}
  A shard of clear glass comes away in your hand.
bob> n
  Earlier here:
  » alice holds glass in the starlight. Colours spill across the desk, and the blank page fills with writing.
  alice solved The Lightwell.
bob> give shard to alice
  You give the glass shard to alice.
bob> hold lens in light
  The light splits into colours, but the page stays blank. It writes only for a reader
alice> give shard to bob
  You give the glass shard to bob.
bob> hold lens up to light
  You hold the brass lens in the shaft of starlight.
  You take up the page of starlight.

# carol carries a look-alike lens: it is not true glass.
carol> @join carol
carol> e
carol> e
carol> buy lens
carol> w
carol> s
carol> whisper {carol}
carol> n
carol> hold lens in light
  You hold up your brass lens, but it only blurs the light: it is not true glass.
carol> hold glass shard in light
  You hold the glass shard in the shaft of starlight.
carol> i
  page of starlight (page, from The Lightwell)

# dave bought the look-alike lens before he made the true one: "lens"
# names both, and the true one is the one held up.
dave> @join dave
dave> e
dave> e
dave> buy lens
dave> w
dave> answer star
dave> n
dave> assemble lens
  You receive the brass lens.
dave> s
dave> s
dave> whisper {dave}
dave> n
dave> hold lens in light
  You hold the brass lens in the shaft of starlight.
  You take up the page of starlight.
`

func TestTranscript(cur realm, t *testing.T) {
	script := strings.NewReplacer(
		"{alice}", words(kittest.Addr("alice")),
		"{bob}", words(kittest.Addr("bob")),
		"{carol}", words(kittest.Addr("carol")),
		"{dave}", words(kittest.Addr("dave")),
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
	if r := world.RoomJSON("lightwell"); !strings.Contains(r, `"solves":4`) {
		t.Errorf("RoomJSON(lightwell): %s", r)
	}
}
