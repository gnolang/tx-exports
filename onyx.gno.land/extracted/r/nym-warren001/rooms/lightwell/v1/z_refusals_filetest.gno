// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Lightwell refuses: a hand in the light, glass the player does not
// carry, a look-alike lens, and a true lens held by someone with no reader's
// mark (no card from the Archivist and no shard from the Glass Room; a
// look-alike card does not count).
//
// (No Storage golden: the world's storage delta for these files came out
// different when the whole suite ran than when one package ran alone.
// docs/arc.md has what each command stored on a local chain; every
// refusal stored 0 bytes.)
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	"gno.land/r/nym-warren001/rooms/glass/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/lightwell/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	bob    = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu") // kittest.Addr("bob")
	author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the rooms' owner under test
)

// words is what a player whispers to the glass door (rooms/glass/v1).
func words(a address) string {
	s := a.String()
	return glass.First(a) + " " + s[len(s)-1:] + s[len(s)-2:len(s)-1] + s[len(s)-3:len(s)-2] + s[len(s)-4:len(s)-3] + s[len(s)-5:len(s)-4]
}

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(author))
	for _, d := range [][4]string{
		{"threshold", "east", "library", "west"}, {"library", "north", "tinker", "south"},
		{"library", "south", "glass", "out"}, {"glass", "north", "lightwell", "glass"}, {"library", "east", "mimic", "west"},
	} {
		world.Dig(cross(cur), d[0], d[1], d[2], d[3])
	}
	// run plays commands; show prints what each one answers. Both play as
	// whoever main last made the caller: testing.SetRealm inside a closure
	// does not change who the world sees.
	run := func(cmds ...string) {
		for _, c := range cmds {
			world.Do(cross(cur), c)
		}
	}
	show := func(cmds ...string) {
		for _, c := range cmds {
			println("> " + c)
			println(world.Do(cross(cur), c))
		}
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	world.Join(cross(cur), "alice")
	run("e", "e", "buy lens", "w", "s", "whisper "+words(alice), "n")
	show("hold hand in light", "hold prism in light", "hold lens in light")

	testing.SetRealm(testing.NewUserRealm(bob))
	world.Join(cross(cur), "bob")
	run("e", "answer star", "n", "assemble lens", "s", "e", "buy card", "w", "s", "whisper "+words(bob), "n", "give shard to alice")
	show("i", "hold lens in light")
}

// Output:
// > hold hand in light
// The starlight falls white on your hand, and on the page, and shows nothing. Carved round the edge of the desk: WHAT THE LIGHT CARRIES, GLASS WILL SHOW.
// > hold prism in light
// You carry nothing like that.
// > hold lens in light
// You hold up your brass lens, but it only blurs the light: it is not true glass. A lens ground at the tinker's would split it, or a shard from the Glass Room.
// > i
// You carry: silver feather (feather, from The Lamplit Library), brass lens (lens, from The Tinker's Workshop), reader's card (card, from The Mimic's Stall).
// > hold lens in light
// The light splits into colours, but the page stays blank. It writes only for a reader: one the Archivist has given a card, or one the Glass Room has given a shard.
