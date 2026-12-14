// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Bindery refuses: binding with no page, with a look-alike page,
// and binding twice; reading the index before binding. The index is
// recomputed from what the player carries every time it is read, so it
// stores nothing.
//
// (No Storage golden: the world's storage delta for these files came out
// different when the whole suite ran than when one package ran alone.
// docs/arc.md has what each command stored on a local chain; every
// refusal stored 0 bytes.)
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/bindery/v1"
	"gno.land/r/nym-warren001/rooms/glass/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/lightwell/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	bob    = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu") // kittest.Addr("bob")
	carol  = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94") // kittest.Addr("carol")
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
		{"threshold", "east", "library", "west"}, {"library", "south", "glass", "out"},
		{"glass", "north", "lightwell", "glass"}, {"lightwell", "up", "bindery", "down"}, {"library", "east", "mimic", "west"},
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
	for _, p := range []struct {
		addr address
		name string
	}{{alice, "alice"}, {bob, "bob"}, {carol, "carol"}} {
		testing.SetRealm(testing.NewUserRealm(p.addr))
		world.Join(cross(cur), p.name)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	run("e", "s", "whisper "+words(carol), "n", "u")
	show("read index", "bind page", "press book")
	testing.SetRealm(testing.NewUserRealm(bob))
	run("e", "e", "buy page", "w", "s", "whisper "+words(bob), "n", "u")
	show("bind page")
	testing.SetRealm(testing.NewUserRealm(alice))
	run("e", "s", "whisper "+words(alice), "n", "hold shard in light", "u", "bind page")
	show("bind page")
}

// Output:
// > read index
// The great book's last pages are missing. Bind a page of starlight into it to begin them.
// > bind page
// You have no page to bind. The pages the index takes are written by the starlight in the lightwell, below.
// > press book
// You have no page to bind. The pages the index takes are written by the starlight in the lightwell, below.
// > bind page
// The index will not take your page: it was not written in the lightwell.
// > bind page
// Your page is bound into the index already. read index shows what it names now.
