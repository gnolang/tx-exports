// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Keystone Vault refuses: the first seal with fewer than three
// realms (look-alikes from one stall count once), the second and third
// seals while too few outside realms are carried, and a seal already open.
// The seals are kept as each player's flag in the world, so the room's own
// realm stores nothing.
//
// (No Storage golden: the world's storage delta for these files came out
// different when the whole suite ran than when one package ran alone.
// docs/arc.md has what each command stored on a local chain; every
// refusal stored 0 bytes.)
package zplayer

import (
	"testing"

	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	_ "gno.land/r/nym-warren001/rooms/vault/v1"
	world "gno.land/r/nym-warren001/world/v1"
	_ "gno.land/r/outsider/stall1/v1"
	_ "gno.land/r/outsider/stall2/v1"
	_ "gno.land/r/outsider/stall3/v1"
	_ "gno.land/r/outsider/stall4/v1"
)

const (
	alice    = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	bob      = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu") // kittest.Addr("bob")
	outsider = address("g1da6hgumfv3jhyh6lta047h6lta047h6l688d2z") // kittest.Addr("outsider")
	author   = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the rooms' owner under test
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(author))
	for _, d := range [][4]string{
		{"threshold", "east", "library", "west"}, {"library", "up", "observatory", "down"},
		{"library", "north", "tinker", "south"}, {"library", "south", "vault", "north"}, {"library", "east", "mimic", "west"},
	} {
		world.Dig(cross(cur), d[0], d[1], d[2], d[3])
	}
	testing.SetRealm(testing.NewUserRealm(outsider))
	for _, d := range [][4]string{
		{"threshold", "west", "stall1", "east"}, {"stall1", "north", "stall2", "south"},
		{"stall2", "north", "stall3", "south"}, {"stall3", "north", "stall4", "south"},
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
	testing.SetRealm(testing.NewUserRealm(bob))
	world.Join(cross(cur), "bob")
	run("e", "s")
	show("present", "show lamp")
	run("n", "e", "buy chart", "buy lens", "buy page", "w", "s")
	show("present", "read seals")

	testing.SetRealm(testing.NewUserRealm(alice))
	world.Join(cross(cur), "alice")
	code := templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", alice, 4)
	run("e", "answer star", "n", "assemble lens", "s", "u", "dial "+code+" on telescope", "d", "s", "present")
	show("present")
	run("n", "w", "w", "take token", "n", "take token", "s", "e", "e", "s", "present")
	show("present")
	run("n", "w", "w", "n", "n", "take token", "n", "take token", "s", "s", "s", "e", "e", "s", "present")
	show("present", "x seals")
}

// Output:
// > present
// You carry things made in 0 realms, 0 realms of them outside gno.land/r/nym-warren001.
// The first seal wants things made in three realms. The Star Chart's three rooms each make one.
// > show lamp
// "show" is not a command here. Type help to see what you can do.
// > present
// You carry things made in 1 realm, 0 realms of them outside gno.land/r/nym-warren001.
// The first seal wants things made in three realms. The Star Chart's three rooms each make one.
// > read seals
// You have opened 0 seals of three. You carry things made in 1 realm, 0 realms of them outside gno.land/r/nym-warren001.
// Set in the floor: THE FIRST SEAL OPENS FOR THINGS MADE IN THREE REALMS. THE SECOND, FOR TWO REALMS BUILT OUTSIDE gno.land/r/nym-warren001. THE THIRD, FOR FOUR. (present what you carry)
// > present
// You carry things made in 3 realms, 0 realms of them outside gno.land/r/nym-warren001.
// The second seal wants things made in two realms outside gno.land/r/nym-warren001, which other builders deploy. It stays shut until such rooms exist and you carry what they make. The signpost in the portal hall tells a builder how.
// > present
// You carry things made in 5 realms, 2 realms of them outside gno.land/r/nym-warren001.
// The third seal wants things made in four realms outside gno.land/r/nym-warren001. It stays shut until there are that many, and you carry what they make.
// > present
// All three seals stand open for you.
// > x seals
// You have opened 3 seals of three. You carry things made in 7 realms, 4 realms of them outside gno.land/r/nym-warren001.
// Set in the floor: THE FIRST SEAL OPENS FOR THINGS MADE IN THREE REALMS. THE SECOND, FOR TWO REALMS BUILT OUTSIDE gno.land/r/nym-warren001. THE THIRD, FOR FOUR. (present what you carry)
